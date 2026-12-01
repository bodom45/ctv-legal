-- Booking backend for santa.html (Supabase / Postgres).
-- The page never touches the tables directly: row level security is on with no policies,
-- and the public key can only call the two functions below.

create table public.santa_slots (
  slot_start timestamptz primary key,
  santa      text not null          -- which Santa is working that time
);

create table public.santa_bookings (
  id          uuid primary key default gen_random_uuid(),
  slot_start  timestamptz not null unique references public.santa_slots(slot_start),
  package     text not null check (package in ('photos','reel','premium')),
  parent_name text not null,
  phone       text not null,
  email       text not null,
  kids        int  not null check (kids between 1 and 6),
  share_ok    boolean not null default false,
  notes       text,
  paid        boolean not null default false,
  created_at  timestamptz not null default now()
);

alter table public.santa_slots    enable row level security;
alter table public.santa_bookings enable row level security;

-- Open and taken times, future only. Returns no customer details.
create function public.santa_list_slots()
returns table (slot_start timestamptz, taken boolean, santa text)
language sql stable security definer set search_path = ''
as $$
  select s.slot_start,
         exists (select 1 from public.santa_bookings b where b.slot_start = s.slot_start),
         s.santa
  from public.santa_slots s
  where s.slot_start > now()
  order by s.slot_start;
$$;

-- Reserve one time. Returns {"ok":true} or {"ok":false,"reason":"taken"|"limit"|"invalid"}.
create function public.santa_book(
  p_slot timestamptz, p_package text, p_name text, p_phone text, p_email text,
  p_kids int, p_share_ok boolean, p_notes text
) returns json
language plpgsql security definer set search_path = ''
as $$
declare
  v_email text := lower(trim(p_email));
  v_phone text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if p_package not in ('photos','reel','premium')
     or length(trim(coalesce(p_name, ''))) not between 2 and 80
     or length(v_phone) not between 10 and 15
     or v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' or length(v_email) > 120
     or p_kids is null or p_kids not between 1 and 6
     or length(coalesce(p_notes, '')) > 300
     or not exists (select 1 from public.santa_slots s where s.slot_start = p_slot and s.slot_start > now())
  then
    return json_build_object('ok', false, 'reason', 'invalid');
  end if;

  -- Two bookings per family, so one person cannot hold the whole day.
  if (select count(*) from public.santa_bookings b where b.email = v_email or b.phone = v_phone) >= 2 then
    return json_build_object('ok', false, 'reason', 'limit');
  end if;

  insert into public.santa_bookings (slot_start, package, parent_name, phone, email, kids, share_ok, notes)
  values (p_slot, p_package, trim(p_name), v_phone, v_email, p_kids, coalesce(p_share_ok, false), nullif(trim(p_notes), ''));
  return json_build_object('ok', true);
exception when unique_violation then
  return json_build_object('ok', false, 'reason', 'taken');
end;
$$;

revoke all on function public.santa_list_slots() from public;
revoke all on function public.santa_book(timestamptz, text, text, text, text, int, boolean, text) from public;
grant execute on function public.santa_list_slots() to anon, authenticated;
grant execute on function public.santa_book(timestamptz, text, text, text, text, int, boolean, text) to anon, authenticated;

-- Session times: 10-minute slots, noon to 4pm Central, Saturdays with Black Santa and Sundays with Latino Santa.
-- Change the dates, Santa or hours here before running.
insert into public.santa_slots (slot_start, santa)
select (d.day::date + t)::timestamp at time zone 'America/Chicago', d.santa
from (values ('2026-12-12','Black Santa'), ('2026-12-13','Latino Santa'),
             ('2026-12-19','Black Santa'), ('2026-12-20','Latino Santa')) as d(day, santa),
     generate_series(interval '12 hours', interval '15 hours 50 minutes', interval '10 minutes') as t;
