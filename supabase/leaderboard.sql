-- Oxalc Fest leaderboard
-- Run once in the Supabase SQL Editor.
--
-- Clients cannot write to the tables directly. Scores enter only through
-- start_run() + submit_score(), which reject distances that are impossible
-- for the elapsed play time.

-- Game physics (index.html): max speed = route.speed + 3 world units per
-- 60 fps frame, 10 units = 1 m. Lima tops out at 6.4 * 60 / 10 = 38.4 m/s.

create table if not exists public.runs (
  id         uuid primary key default gen_random_uuid(),
  route      text not null check (route in ('cajamarca', 'chiclayo', 'lima')),
  started_at timestamptz not null default now(),
  used       boolean not null default false
);

create table if not exists public.scores (
  id         bigint generated always as identity primary key,
  name       text not null check (char_length(btrim(name)) between 1 and 20),
  route      text not null check (route in ('cajamarca', 'chiclayo', 'lima')),
  meters     integer not null check (meters between 1 and 100000),
  created_at timestamptz not null default now()
);

create index if not exists scores_route_meters_idx on public.scores (route, meters desc);

alter table public.runs   enable row level security;
alter table public.scores enable row level security;

-- Public read of scores only. No insert/update/delete policies on purpose.
drop policy if exists "scores are public" on public.scores;
create policy "scores are public" on public.scores for select to anon, authenticated using (true);

-- Best score per player and route.
create or replace view public.leaderboard
with (security_invoker = true) as
select distinct on (route, lower(btrim(name)))
  btrim(name) as name, route, meters, created_at
from public.scores
order by route, lower(btrim(name)), meters desc, created_at asc;

grant select on public.scores to anon, authenticated;
grant select on public.leaderboard to anon, authenticated;

-- Called when a game starts. Returns the run id the client must submit with.
create or replace function public.start_run(p_route text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  if p_route not in ('cajamarca', 'chiclayo', 'lima') then
    raise exception 'invalid route';
  end if;

  delete from runs where started_at < now() - interval '1 day';

  insert into runs (route) values (p_route) returning id into v_id;
  return v_id;
end;
$$;

-- Called when a game ends. Each run can submit once, even if rejected.
-- Returns false instead of raising on a rejected score, so the run stays
-- burned (an exception would roll back the "used" flag).
drop function if exists public.submit_score(uuid, text, integer);
create or replace function public.submit_score(p_run uuid, p_name text, p_meters integer)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_run     runs%rowtype;
  v_elapsed double precision;
  v_max     integer;
begin
  select * into v_run from runs where id = p_run for update;

  if not found or v_run.used then
    raise exception 'invalid run';
  end if;

  update runs set used = true where id = p_run;

  v_elapsed := extract(epoch from now() - v_run.started_at);
  -- 40 m/s is above the real 38.4 m/s cap; +30 m covers clock jitter.
  v_max := floor(v_elapsed * 40) + 30;

  if p_meters is null or p_meters < 1 or p_meters > v_max
     or p_name is null or char_length(btrim(p_name)) not between 1 and 20 then
    return false;
  end if;

  insert into scores (name, route, meters)
  values (btrim(p_name), v_run.route, p_meters);
  return true;
end;
$$;

revoke all on function public.start_run(text) from public;
revoke all on function public.submit_score(uuid, text, integer) from public;
grant execute on function public.start_run(text) to anon, authenticated;
grant execute on function public.submit_score(uuid, text, integer) to anon, authenticated;
