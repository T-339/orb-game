-- Orb game: tables, security and game logic.
-- Run this whole file once in the Supabase SQL editor.

-- ---------- tables ----------
create table if not exists public.groups(
  id uuid primary key default gen_random_uuid(),
  code text unique not null,
  name text not null,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  deadline timestamptz not null,
  lock_at timestamptz not null,            -- secret: scores freeze here
  snapshot_done boolean not null default false,
  ended_notified boolean not null default false,
  pot_rate numeric not null default 120,   -- pending points per hour (fills the cap in about 8 hours)
  pot_cap numeric not null default 1000,
  drain_per_sec numeric not null default 15,
  wrong_penalty numeric not null default 50,
  stuck_hours numeric not null default 12,
  stuck_penalty numeric not null default 200,
  wild_hours numeric not null default 0.25,  -- minimum gap between wild orb drops
  immune_hours numeric not null default 3,
  quiet_start int not null default 22,
  quiet_end int not null default 8,
  tz text not null default 'Europe/London'
);

create table if not exists public.players(
  id uuid primary key,                     -- the player's auth user id
  group_id uuid not null references public.groups(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 24),
  photo_path text,
  joined_at timestamptz not null default now(),
  banked numeric not null default 0,
  final_banked numeric,                    -- score at the secret lock
  pending_base numeric not null default 0,
  pending_since timestamptz not null default now(),
  can_fire boolean not null default false,
  inventory jsonb not null default '{}'::jsonb,
  immune_until timestamptz,
  streak int not null default 0
);
create index if not exists players_group on public.players(group_id);

create table if not exists public.balls(
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  target uuid not null references public.players(id) on delete cascade,
  sender uuid references public.players(id) on delete set null,
  modifier text,
  status text not null default 'waiting' check (status in ('waiting','playing','solved','exploded')),
  created_at timestamptz not null default now(),
  opened_at timestamptz,
  finished_at timestamptz
);
create index if not exists balls_target on public.balls(target, status);
create index if not exists balls_group on public.balls(group_id, status);

create table if not exists public.events(
  id bigint generated always as identity primary key,
  group_id uuid not null references public.groups(id) on delete cascade,
  kind text not null,                      -- joined, cashed, caught, exploded, ended
  actor uuid,
  created_at timestamptz not null default now(),
  pushed boolean not null default false
);
create index if not exists events_unpushed on public.events(pushed) where not pushed;

create table if not exists public.push_subs(
  endpoint text primary key,
  player uuid not null references public.players(id) on delete cascade,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);

-- ---------- lobby columns (added after the first version) ----------
alter table public.groups add column if not exists started_at timestamptz;
alter table public.groups add column if not exists duration_minutes int not null default 10080;
alter table public.groups alter column deadline drop not null;
alter table public.groups alter column lock_at drop not null;
alter table public.players add column if not exists ready boolean not null default false;
alter table public.groups add column if not exists truce_target numeric;
alter table public.groups add column if not exists truce_at timestamptz;
alter table public.groups add column if not exists truce_rate numeric;
alter table public.players add column if not exists last_icon_at timestamptz;
alter table public.players add column if not exists slot_spins int not null default 0;
alter table public.players add column if not exists icon_run text;
alter table public.players add column if not exists icon_run_n int not null default 0;
-- shields from the slot machine: each one saves your pot once when someone else cashes in
alter table public.players add column if not exists shields int not null default 0;
alter table public.groups add column if not exists expected int;
alter table public.players add column if not exists avatar text;            -- card avatar, e.g. 'K_heart' (unique within a game)
alter table public.players add column if not exists sword int not null default 0;   -- 0 or 1: parries the next catch
alter table public.players add column if not exists sword_at timestamptz;      -- when the sword was earned
alter table public.players add column if not exists sword_until timestamptz;   -- and when it runs out   -- how many players the lobby waits for before starting
alter table public.players add column if not exists shield_wear numeric not null default 0;   -- gust damage the current shield has soaked up
-- heat: every cash-in adds 1, and it cools off over time. 1.5+ puts you in the hot seat, 2.5+ tilts your machine
alter table public.players add column if not exists heat numeric not null default 0;
alter table public.players add column if not exists heat_at timestamptz;
-- ringing the bell tilts your machine for a while (and drops the puck back to zero)
alter table public.players add column if not exists tilt_until timestamptz;
-- the house tray: spillage from tilted machines, scooped by the next patient player to cash in
alter table public.groups add column if not exists house_tray numeric not null default 0;
alter table public.events add column if not exists amount numeric;

create table if not exists public.duels(
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  challenger uuid not null references public.players(id) on delete cascade,
  target uuid not null references public.players(id) on delete cascade,
  prize numeric not null,
  status text not null default 'pending' check (status in ('pending','armed','done','declined','void')),
  created_at timestamptz not null default now(),
  draw_at timestamptz,
  winner uuid,
  early boolean not null default false,
  finished_at timestamptz
);
alter table public.duels enable row level security;
-- no secret score freeze any more: scores count right up to the end
update public.groups set lock_at = deadline where deadline is not null and lock_at <> deadline;
update public.groups set started_at = created_at,
       duration_minutes = greatest(10, round(extract(epoch from deadline - created_at) / 60))
 where started_at is null and deadline is not null;

-- Nobody reads or writes tables directly; everything goes through the functions below.
alter table public.groups enable row level security;
alter table public.players enable row level security;
alter table public.balls enable row level security;
alter table public.events enable row level security;
alter table public.push_subs enable row level security;

-- Players may watch their own group's events live (no scores in them).
create or replace function public._my_group() returns uuid
language sql stable security definer set search_path = public as $$
  select group_id from public.players where id = auth.uid()
$$;
drop policy if exists "group events" on public.events;
create policy "group events" on public.events for select to authenticated
  using (group_id = public._my_group());

-- ---------- helpers ----------
create or replace function public._me() returns public.players
language plpgsql stable security definer set search_path = public as $$
declare p public.players;
begin
  select * into p from public.players where id = auth.uid();
  if not found then raise exception 'not in a game'; end if;
  return p;
end $$;

-- Pending points right now: grows at pot_rate per hour with no upper limit, frozen at the secret lock.
-- The last-placed player gets a hidden 25% boost while under 90% of the next player.
create or replace function public._pending(p public.players, g public.groups) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare hrs numeric; mult numeric := 1; nxt numeric;
begin
  if g.started_at is null then return 0; end if;
  hrs := greatest(0, extract(epoch from (least(now(), g.lock_at) - p.pending_since)) / 3600);
  select min(banked) into nxt from public.players where group_id = p.group_id and id <> p.id and banked > p.banked;
  if nxt is not null and p.banked < 0.9 * nxt
     and not exists(select 1 from public.players where group_id = p.group_id and id <> p.id and banked <= p.banked) then
    mult := 1.25;
  end if;
  return p.pending_base + g.pot_rate * hrs * mult;
end $$;

-- Freeze everyone's score the first time anything happens after the secret lock.
create or replace function public._snapshot(gid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.groups set snapshot_done = true
   where id = gid and not snapshot_done and now() >= lock_at;
  if found then
    update public.players set final_banked = banked where group_id = gid;
  end if;
end $$;

create or replace function public._code() returns text language sql volatile as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random() * 32)::int, 1), '')
  from generate_series(1, 6)
$$;

-- ---------- joining ----------
drop function if exists public.create_group(text, text, int);
-- ---------- card avatars ----------
-- 18 suits x King, Queen, Jack, Ace. Each suit is one of the game's icons ('bluebar' is the blue BAR icon 'barblue').
create or replace function public._avatar_ok(a text) returns boolean language sql immutable as $$
  -- shield and sword never drop as icons, so they aren't offered as suits
  select a ~ '^[KQJA]_(heart|clover|cherry|seven|grapes|lemon|orange|melon|coin|crown|diamond|bar|bluebar|bell|horseshoe|star)$'
$$;
create or replace function public._avatar_icon(a text) returns text language sql immutable as $$
  select case split_part(a, '_', 2) when 'bluebar' then 'barblue' else split_part(a, '_', 2) end
$$;
create or replace function public._free_avatar(gid uuid) returns text language sql volatile as $$
  select r || '_' || s from unnest(array['K','Q','J','A']) r,
    unnest(array['heart','clover','cherry','seven','grapes','lemon','orange','melon','coin','crown','diamond','bar','bluebar','bell','horseshoe','star']) s
   where not exists(select 1 from public.players p where p.group_id = gid and p.avatar = r || '_' || s)
   order by random() limit 1
$$;
-- a sword only lasts 10% of the time left in the game (at least 5 minutes), so it can't be saved up for a huge haul
create or replace function public._has_sword(p public.players) returns boolean language sql stable as $$
  select p.sword > 0 and coalesce(p.sword_until > now(), false)
$$;

-- sends a test notification to just this player, so they can see notifications really arrive
create or replace function public.test_push() returns boolean
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin
  p := public._me();
  if not exists(select 1 from public.push_subs where player = p.id) then return false; end if;
  insert into public.events(group_id, kind, actor) values (p.group_id, 'test_push', p.id);
  return true;
end $$;

create or replace function public.set_avatar(p_avatar text) returns void
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin
  p := public._me();
  if not public._avatar_ok(p_avatar) then raise exception 'unknown card'; end if;
  if exists(select 1 from public.players where group_id = p.group_id and avatar = p_avatar and id <> p.id) then
    raise exception 'someone else has that card';
  end if;
  update public.players set avatar = p_avatar where id = p.id;
  insert into public.events(group_id, kind, actor) values (p.group_id, 'ready', p.id);   -- nudges everyone's lobby to refresh
end $$;

create or replace function public.create_group(p_group_name text, p_player_name text, p_minutes int default 10080)
returns json language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); gid uuid; c text;
begin
  if uid is null then raise exception 'not signed in'; end if;
  if exists(select 1 from public.players where id = uid) then raise exception 'already in a game'; end if;
  loop c := public._code(); exit when not exists(select 1 from public.groups where code = c); end loop;
  insert into public.groups(code, name, created_by, duration_minutes)
  values (c, left(coalesce(nullif(trim(p_group_name), ''), 'Orb'), 40), uid, greatest(5, least(86400, coalesce(p_minutes, 10080))))
  returning id into gid;
  perform public._apply_speed(gid);
  insert into public.players(id, group_id, name, avatar) values (uid, gid, left(trim(p_player_name), 24), public._free_avatar(gid));
  return json_build_object('code', c);
end $$;

-- Game speed follows its length. Pots have no limit and fill at least 2,400 a minute (40 a second), so the pot
-- always out-earns tapping icons (about 1,000 a minute flat out); very short games fill faster than that.
-- pot_cap is now the "reference pot": what a pot holds after 1/21 of the game. It sizes the coin pile and scales
-- everything measured against a pot: ball-game drain, wrong-spot penalty, exploding orbs and truce targets.
-- Orbs go off after 1/14 of the game ignored. Quiet hours only for games of a day or more.
create or replace function public._apply_speed(gid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare d numeric; r numeric; ref numeric;
begin
  select duration_minutes / 60.0 into d from public.groups where id = gid;
  r := greatest(1000 / greatest(d / 21.0, 0.5 / 60.0), 144000);
  ref := round(r * greatest(d / 21.0, 0.5 / 60.0));
  update public.groups set
    pot_rate = round(r, 2), pot_cap = ref,
    drain_per_sec = round(15 * ref / 1000.0, 2), wrong_penalty = round(50 * ref / 1000.0), stuck_penalty = round(200 * ref / 1000.0),
    wild_hours = greatest(1 / 60.0, d / 672.0),
    stuck_hours = greatest(1 / 60.0, d / 14.0),
    immune_hours = greatest(1 / 60.0, d / 56.0),
    quiet_start = case when d >= 24 then 22 else 0 end,
    quiet_end = case when d >= 24 then 8 else 0 end
  where id = gid;
end $$;

create or replace function public._start(gid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g public.groups;
begin
  update public.groups set started_at = now(),
         deadline = now() + make_interval(mins => duration_minutes),
         lock_at = now() + make_interval(mins => duration_minutes)
   where id = gid and started_at is null
  returning * into g;
  if not found then return; end if;
  perform public._apply_speed(gid);
  update public.players set pending_base = 0, pending_since = now(), banked = 0, ready = true, shields = 0, heat = 0, heat_at = null, tilt_until = null where group_id = gid;
  update public.groups set house_tray = 0 where id = gid;
  insert into public.events(group_id, kind) values (gid, 'started');
end $$;

-- the lobby waits for this many players (anyone in the lobby can change it: whoever sent the invite knows best)
create or replace function public.set_expected(p_n int) returns void
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups; n int;
begin
  p := public._me();
  select * into g from public.groups where id = p.group_id;
  if g.started_at is not null then return; end if;
  select count(*) into n from public.players where group_id = g.id;
  update public.groups set expected = least(5, greatest(n, coalesce(p_n, n))) where id = g.id;
  insert into public.events(group_id, kind, actor) values (g.id, 'ready', p.id);
  -- lowering the number can mean everyone here is ready to go
  if n >= 2 and n >= least(5, greatest(n, coalesce(p_n, n))) and not exists(select 1 from public.players where group_id = g.id and not ready) then
    perform public._start(g.id);
  end if;
end $$;

create or replace function public.set_ready(p_ready boolean) returns json
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups;
begin
  p := public._me();
  select * into g from public.groups where id = p.group_id;
  if g.started_at is not null then return json_build_object('started', true); end if;
  update public.players set ready = coalesce(p_ready, true) where id = p.id;
  insert into public.events(group_id, kind, actor) values (g.id, 'ready', p.id);
  -- starts by itself once everyone is ready AND everyone invited has joined (the host can still start early)
  if (select count(*) from public.players where group_id = g.id) >= greatest(2, coalesce(g.expected, 2))
     and not exists(select 1 from public.players where group_id = g.id and not ready) then
    perform public._start(g.id);
    return json_build_object('started', true);
  end if;
  return json_build_object('started', false);
end $$;

create or replace function public.start_now() returns void
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups;
begin
  p := public._me();
  select * into g from public.groups where id = p.group_id;
  if g.created_by <> p.id then raise exception 'only the game creator can start early'; end if;
  if (select count(*) from public.players where group_id = g.id) < 2 then raise exception 'you need at least 2 players'; end if;
  perform public._start(g.id);
end $$;

create or replace function public.set_duration(p_minutes int) returns void
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups;
begin
  p := public._me();
  select * into g from public.groups where id = p.group_id;
  if g.created_by <> p.id then raise exception 'only the game creator can change the length'; end if;
  if g.started_at is not null then raise exception 'the game has already started'; end if;
  update public.groups set duration_minutes = greatest(5, least(86400, p_minutes)) where id = g.id;
  perform public._apply_speed(g.id);
  update public.players set ready = false where group_id = g.id;   -- everyone re-confirms the new length
  insert into public.events(group_id, kind, actor) values (g.id, 'ready', p.id);
end $$;

create or replace function public.join_group(p_code text, p_player_name text)
returns json language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); g public.groups;
begin
  if uid is null then raise exception 'not signed in'; end if;
  if exists(select 1 from public.players where id = uid) then raise exception 'already in a game'; end if;
  select * into g from public.groups where code = upper(trim(p_code));
  if not found then raise exception 'no game with that code'; end if;
  if g.deadline is not null and now() >= g.deadline then raise exception 'that game has finished'; end if;
  if (select count(*) from public.players where group_id = g.id) >= 5 then raise exception 'that game is full'; end if;
  insert into public.players(id, group_id, name, avatar) values (uid, g.id, left(trim(p_player_name), 24), public._free_avatar(g.id));
  insert into public.events(group_id, kind, actor) values (g.id, 'joined', uid);
  return json_build_object('code', g.code);
end $$;

create or replace function public.leave_group() returns void
language plpgsql security definer set search_path = public as $$
begin delete from public.players where id = auth.uid(); end $$;

create or replace function public.set_profile(p_name text default null, p_photo text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.players set
    name = coalesce(left(nullif(trim(p_name), ''), 24), name),
    photo_path = coalesce(p_photo, photo_path)
  where id = auth.uid();
end $$;

create or replace function public.save_push(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._me();
  insert into public.push_subs(endpoint, player, p256dh, auth) values (p_endpoint, auth.uid(), p_p256dh, p_auth)
  on conflict (endpoint) do update set player = excluded.player, p256dh = excluded.p256dh, auth = excluded.auth;
end $$;

-- ---------- state (never reveals other players' scores, nominations or the lock) ----------
-- ---------- quickdraw duels ----------
create or replace function public._duel_transfer(d public.duels, w uuid, l uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.players set banked = greatest(0, banked - d.prize) where id = l;
  update public.players set banked = banked + d.prize where id = w;
end $$;

-- unanswered challenges count as declined after 45s; duels nobody taps are void 15s after the draw
create or replace function public._duel_expire(gid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare d public.duels;
begin
  for d in select * from public.duels where group_id = gid and status = 'pending' and created_at < now() - interval '45 seconds' for update loop
    perform public._duel_transfer(d, d.challenger, d.target);
    update public.duels set status = 'declined', winner = d.challenger, finished_at = now() where id = d.id;
    insert into public.events(group_id, kind, actor) values (gid, 'duel_done', d.challenger);
  end loop;
  update public.duels set status = 'void', finished_at = now()
   where group_id = gid and status = 'armed' and draw_at < now() - interval '15 seconds';
end $$;

create or replace function public._my_duel(pid uuid) returns json
language plpgsql security definer set search_path = public as $$
declare d public.duels; gid uuid;
begin
  select group_id into gid from public.players where id = pid;
  perform public._duel_expire(gid);
  select * into d from public.duels where (challenger = pid or target = pid)
     and (status in ('pending','armed') or finished_at > now() - interval '12 seconds')
   order by created_at desc limit 1;
  if not found then return null; end if;
  return json_build_object('id', d.id, 'status', d.status, 'prize', round(d.prize),
    'role', case when d.challenger = pid then 'challenger' else 'target' end,
    'opponent', (select name from public.players where id = case when d.challenger = pid then d.target else d.challenger end),
    'created_at', d.created_at, 'draw_at', d.draw_at, 'winner_is_me', d.winner = pid, 'early', d.early);
end $$;

create or replace function public.duel_respond(p_accept boolean) returns json
language plpgsql security definer set search_path = public as $$
declare me public.players; d public.duels;
begin
  me := public._me();
  perform public._duel_expire(me.group_id);
  select * into d from public.duels where target = me.id and status = 'pending' order by created_at desc limit 1 for update;
  if not found then raise exception 'that challenge has gone'; end if;
  if coalesce(p_accept, false) then
    update public.duels set status = 'armed', draw_at = now() + make_interval(secs => 3 + random() * 17) where id = d.id;
    insert into public.events(group_id, kind, actor) values (d.group_id, 'duel_on', me.id);
  else
    perform public._duel_transfer(d, d.challenger, d.target);
    update public.duels set status = 'declined', winner = d.challenger, finished_at = now() where id = d.id;
    insert into public.events(group_id, kind, actor) values (d.group_id, 'duel_done', d.challenger);
  end if;
  return public._my_duel(me.id);
end $$;

create or replace function public.duel_tap() returns json
language plpgsql security definer set search_path = public as $$
declare me public.players; d public.duels; other uuid;
begin
  me := public._me();
  select * into d from public.duels where (challenger = me.id or target = me.id) and status = 'armed'
   order by created_at desc limit 1 for update;
  if not found then return public._my_duel(me.id); end if;
  other := case when d.challenger = me.id then d.target else d.challenger end;
  if now() < d.draw_at then          -- too early: the other player wins
    perform public._duel_transfer(d, other, me.id);
    update public.duels set status = 'done', winner = other, early = true, finished_at = now() where id = d.id;
    insert into public.events(group_id, kind, actor) values (d.group_id, 'duel_done', other);
  else                                -- first tap after the draw wins
    perform public._duel_transfer(d, me.id, other);
    update public.duels set status = 'done', winner = me.id, finished_at = now() where id = d.id;
    insert into public.events(group_id, kind, actor) values (d.group_id, 'duel_done', me.id);
  end if;
  return public._my_duel(me.id);
end $$;

-- heat rules scale with the game: short games are frantic by design, so they are far more forgiving
--   game length   hot seat   bell (tilt)   one point cools in   tilt lasts
--   up to 10 min    2.5          4              6-12 s             15-30 s
--   up to 1 hour    2            3.5            up to 72 s         up to 3 min
--   longer          1.5          3              up to 15 min       up to 10 min
create or replace function public._cool_secs(g public.groups) returns numeric language sql immutable as $$
  select least(900, greatest(5, coalesce(g.duration_minutes, 60) * 60 / 50.0))
$$;
create or replace function public._heat_seat(g public.groups) returns numeric language sql immutable as $$
  select case when coalesce(g.duration_minutes, 60) <= 10 then 2.5 when g.duration_minutes <= 60 then 2 else 1.5 end::numeric
$$;
create or replace function public._heat_tilt(g public.groups) returns numeric language sql immutable as $$
  select case when coalesce(g.duration_minutes, 60) <= 10 then 4 when g.duration_minutes <= 60 then 3.5 else 3 end::numeric
$$;
create or replace function public._tilt_secs(g public.groups) returns numeric language sql immutable as $$
  select least(600, greatest(15, coalesce(g.duration_minutes, 60) * 60 / 20.0))
$$;
create or replace function public._heat(p public.players, g public.groups) returns numeric language sql stable as $$
  select greatest(0, coalesce(p.heat, 0) - coalesce(extract(epoch from now() - p.heat_at), 0) / public._cool_secs(g))
$$;
create or replace function public._hot(p public.players, g public.groups) returns boolean language sql stable as $$
  select coalesce(p.tilt_until > now(), false) or public._heat(p, g) >= public._heat_seat(g)
$$;

create or replace function public.my_state() returns json
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups;
begin
  select * into p from public.players where id = auth.uid();
  if not found then return json_build_object('in_game', false); end if;
  select * into g from public.groups where id = p.group_id;
  -- a finished round goes back to the lobby by itself after 15 minutes
  if g.deadline is not null and now() > g.deadline + interval '15 minutes' then
    perform public._reset_group(g.id);
    select * into g from public.groups where id = p.group_id;
    select * into p from public.players where id = p.id;
  end if;
  return json_build_object(
    'in_game', true,
    'now', now(),
    'me', json_build_object('id', p.id, 'name', p.name, 'photo', p.photo_path, 'avatar', p.avatar,
      'sword', case when public._has_sword(p) then 1 else 0 end, 'sword_left', case when public._has_sword(p) then round(extract(epoch from p.sword_until - now())) else 0 end,
      'sword_total', case when public._has_sword(p) then round(extract(epoch from p.sword_until - p.sword_at)) else 0 end,
      'banked', round(p.banked), 'pending', round(public._pending(p, g), 2),
      'inventory', p.inventory, 'can_fire', p.can_fire, 'ready', p.ready, 'slot_spins', p.slot_spins, 'shields', p.shields, 'shield_wear', round(p.shield_wear / greatest(1, g.pot_cap * 0.1), 2),
      'heat', round(public._heat(p, g), 3), 'cool_secs', public._cool_secs(g), 'seat', public._heat_seat(g), 'tilt', public._heat_tilt(g),
      'tilt_left', round(greatest(0, coalesce(extract(epoch from p.tilt_until - now()), 0))::numeric, 1)),
    'group', json_build_object('id', g.id, 'name', g.name, 'code', g.code, 'deadline', g.deadline,
      'started', g.started_at is not null, 'duration', g.duration_minutes, 'truce', g.truce_target,
      'truce_at', g.truce_at, 'truce_rate', g.truce_rate,
      'stuck_hours', g.stuck_hours, 'quiet', g.quiet_start <> g.quiet_end,
      'ended', coalesce(now() >= g.deadline, false), 'rate', g.pot_rate, 'cap', g.pot_cap,
      'drain', g.drain_per_sec, 'penalty', g.wrong_penalty, 'is_admin', g.created_by = p.id, 'house_tray', round(g.house_tray), 'expected', g.expected),
    'duel', public._my_duel(p.id),
    'members', (select json_agg(json_build_object('id', m.id, 'name', m.name, 'photo', m.photo_path, 'avatar', m.avatar, 'ready', m.ready, 'heat', round(public._heat(m, g), 2), 'hot', public._hot(m, g)) order by m.joined_at)
                from public.players m where m.group_id = g.id));
end $$;

-- ---------- cash in ----------
create or replace function public.cash_in() returns json
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups; b public.balls; pend numeric; broke numeric := 0; won numeric := 0; tv numeric; shielded uuid[];
        h0 numeric; h1 numeric; spill numeric := 0; scoop numeric := 0; was_tilted boolean; rang boolean := false;
begin
  select * into p from public.players where id = auth.uid() for update;
  if not found then raise exception 'not in a game'; end if;
  select * into g from public.groups where id = p.group_id;
  if g.started_at is null then raise exception 'the game has not started yet'; end if;
  if now() >= g.deadline then raise exception 'the round is over'; end if;
  perform public._snapshot(g.id);

  -- a ball already in play (app closed mid-puzzle): resume it
  select * into b from public.balls where target = p.id and status = 'playing' order by opened_at limit 1;
  if found then
    return json_build_object('caught', true, 'resumed', true, 'ball_id', b.id, 'modifier', b.modifier,
                              'pending', round(p.pending_base, 2), 'banked', round(p.banked));
  end if;

  pend := public._pending(p, g);
  -- heat: every cash-in adds a point; reaching the bell tilts your machine for a set time and the puck drops back to 0
  h0 := public._heat(p, g); h1 := h0 + 1; was_tilted := coalesce(p.tilt_until > now(), false);
  if h1 >= public._heat_tilt(g) then
    rang := true; h1 := 0;
    update public.players set heat = 0, heat_at = now(), tilt_until = now() + make_interval(secs => public._tilt_secs(g)::int) where id = p.id;
    insert into public.events(group_id, kind, actor) values (g.id, 'tilt', p.id);
  else
    update public.players set heat = h1, heat_at = now() where id = p.id;
  end if;
  -- truce: a shared meter climbs to the target within 20 seconds and keeps rising.
  -- Cash in before the target: docked the target. After it: win whatever the meter shows.
  -- a truce nobody claimed within a minute of GO has fizzled
  if g.truce_target is not null and g.truce_rate > 0
     and now() > g.truce_at + make_interval(secs => (g.truce_target / g.truce_rate + 60)::int) then
    update public.groups set truce_target = null, truce_at = null, truce_rate = null where id = g.id;
    insert into public.events(group_id, kind) values (g.id, 'truce_expired');
    g.truce_target := null;
  end if;
  if g.truce_target is not null then
    tv := least(g.truce_target * 3, coalesce(g.truce_rate, 0) * extract(epoch from now() - g.truce_at));
    update public.groups set truce_target = null, truce_at = null, truce_rate = null where id = g.id;
    if tv < g.truce_target then
      -- docked the target, but never more than a quarter of what you've banked
      broke := round(least(g.truce_target, p.banked * 0.25));
      update public.players set banked = greatest(0, banked - broke) where id = p.id;
      insert into public.events(group_id, kind, actor) values (g.id, 'truce_broken', p.id);
    else
      update public.players set banked = banked + round(tv) where id = p.id;
      insert into public.events(group_id, kind, actor) values (g.id, 'truce_over', p.id);
      won := round(tv);
    end if;
    select * into p from public.players where id = p.id;
  end if;
  select * into b from public.balls where target = p.id and status = 'waiting' order by created_at limit 1 for update;
  if found and public._has_sword(p) then
    -- the sword parries: half the pot is still lost, the other half is banked on the spot, no ball game,
    -- and you go straight to the Peggle board (with the usual breather afterwards)
    update public.balls set status = 'solved', opened_at = now(), finished_at = now() where id = b.id;
    update public.players set sword = 0, banked = banked + round(pend / 2), pending_base = 0, pending_since = now(), can_fire = true,
           heat = 0, heat_at = now(), tilt_until = null,
           immune_until = greatest(coalesce(immune_until, now()), now() + make_interval(secs => greatest(10, g.duration_minutes * 60 / 56.0)::int))
     where id = p.id;
    insert into public.events(group_id, kind, actor, amount) values (g.id, 'parried', p.id, round(pend / 2));
    select * into p from public.players where id = p.id;
    return json_build_object('caught', true, 'parried', true, 'ball_id', b.id, 'modifier', b.modifier, 'lost', round(pend / 2),
                             'banked', round(p.banked), 'broke_truce', broke, 'won_truce', won);
  end if;
  if found then
    update public.balls set status = 'playing', opened_at = now() where id = b.id;
    update public.players set pending_base = pend / 2, pending_since = now() where id = p.id;
    insert into public.events(group_id, kind, actor, amount) values (g.id, 'caught', p.id, round(pend / 2));
    return json_build_object('caught', true, 'resumed', false, 'ball_id', b.id, 'modifier', b.modifier,
                             'pending', round(pend / 2, 2), 'banked', round(p.banked), 'broke_truce', broke, 'won_truce', won,
                             'heat', h1, 'cool_secs', public._cool_secs(g), 'rang', rang, 'tilt_left', case when rang then public._tilt_secs(g) else 0 end);
  end if;

  -- a tilted machine spills 30% of the cash-in into the house tray;
  -- a fully cooled-off player scoops whatever is in the tray
  if rang or was_tilted then spill := round(pend * 0.3, 2); end if;
  if h0 < 0.5 and not was_tilted and g.house_tray > 0 then scoop := g.house_tray; end if;
  update public.groups set house_tray = house_tray - scoop + spill where id = g.id;
  update public.players set banked = banked + pend - spill + scoop, pending_base = 0, pending_since = now() where id = p.id;
  -- a shield blocks every gust while you have one. Each shield soaks up gusts worth 10% of the reference pot in total,
  -- then breaks: a big gust breaks one straight away, small ones wear it down bit by bit
  select coalesce(array_agg(o.id), '{}') into shielded from public.players o
   where o.group_id = g.id and o.id <> p.id and o.shields > 0 and least(public._pending(o, g), pend) >= 1
     and not exists(select 1 from public.balls where target = o.id and status = 'playing');
  update public.players o set shield_wear = case when o.shield_wear + least(public._pending(o, g), pend) >= g.pot_cap * 0.1 then 0
                                                 else o.shield_wear + least(public._pending(o, g), pend) end,
                              shields = case when o.shield_wear + least(public._pending(o, g), pend) >= g.pot_cap * 0.1 then o.shields - 1 else o.shields end
   where o.id = any(shielded);
  -- (awards) how much each gust actually took
  insert into public.events(group_id, kind, actor, amount)
   select g.id, 'gusted', o.id, round(least(public._pending(o, g), pend)) from public.players o
    where o.group_id = g.id and o.id <> p.id and not (o.id = any(shielded)) and least(public._pending(o, g), pend) >= 1
      and not exists(select 1 from public.balls where target = o.id and status = 'playing');
  update public.players o set pending_base = greatest(0, public._pending(o, g) - pend), pending_since = now()
   where o.group_id = g.id and o.id <> p.id and not (o.id = any(shielded))
     and not exists(select 1 from public.balls where target = o.id and status = 'playing');
  insert into public.events(group_id, kind, actor, amount) values (g.id, 'cashed', p.id, round(pend, 2));
  insert into public.events(group_id, kind, actor) select g.id, 'shielded', unnest(shielded);
  if scoop > 0 then insert into public.events(group_id, kind, actor, amount) values (g.id, 'scoop', p.id, round(scoop)); end if;
  return json_build_object('caught', false, 'amount', round(pend), 'banked', round(p.banked + pend - spill + scoop), 'broke_truce', broke, 'won_truce', won,
                           'heat', h1, 'cool_secs', public._cool_secs(g), 'spill', round(spill), 'scoop', round(scoop), 'house_tray', round(g.house_tray - scoop + spill),
                           'rang', rang, 'tilt_left', case when rang then public._tilt_secs(g)
                                                           else round(greatest(0, coalesce(extract(epoch from p.tilt_until - now()), 0))::numeric, 1) end);
end $$;

-- ---------- finish a ball ----------
create or replace function public.finish_ball(p_ball uuid, p_seconds numeric, p_wrong int, p_bonus numeric, p_drops jsonb default '{}'::jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups; b public.balls; secs numeric; rate numeric; used numeric;
        from_pend numeric; leftover numeric; nb numeric; inv jsonb; k text; v int;
begin
  select * into p from public.players where id = auth.uid() for update;
  if not found then raise exception 'not in a game'; end if;
  select * into g from public.groups where id = p.group_id;
  select * into b from public.balls where id = p_ball and target = p.id and status = 'playing' for update;
  if not found then raise exception 'no ball in play'; end if;
  perform public._snapshot(g.id);
  if g.deadline is not null and now() >= g.deadline then
    update public.balls set status = 'solved', finished_at = now() where id = b.id;
    return json_build_object('over', true, 'banked', round(p.banked), 'used', 0, 'leftover', 0, 'inventory', p.inventory);
  end if;

  secs := greatest(1, least(3600, coalesce(p_seconds, 60)));
  rate := g.drain_per_sec * (1 + p.banked / (g.pot_cap * 10));   -- hidden: leaders drain faster
  if b.modifier = 'drain' then rate := rate * 2; end if;
  used := rate * secs + greatest(0, least(50, coalesce(p_wrong, 0))) * g.wrong_penalty;
  from_pend := least(p.pending_base, used);
  leftover := p.pending_base - from_pend;
  nb := greatest(0, p.banked - (used - from_pend)) + greatest(0, least(300, coalesce(p_bonus, 0))) + leftover;

  inv := p.inventory;
  for k, v in select key, least(5, greatest(0, value::int)) from jsonb_each_text(coalesce(p_drops, '{}'::jsonb))
              where key in ('invis','slippery','extra','jumpy','drain','splatter')
                 or (key = 'quickdraw' and g.duration_minutes <= 10) loop
    inv := jsonb_set(inv, array[k], to_jsonb(coalesce((inv ->> k)::int, 0) + v));
  end loop;

  -- (awards) how long it took, and everything being caught cost: the half of the pot that went straight away
  -- (the same size as the half that was saved) plus whatever drained while playing
  insert into public.events(group_id, kind, actor, amount) values (g.id, 'solved', p.id, round(secs, 1));
  insert into public.events(group_id, kind, actor, amount) values (g.id, 'ouch', p.id, round(p.pending_base + least(used, p.pending_base + p.banked)));
  -- playing the ball game cools you right off
  -- and buys you a breather: no new orbs for a while (1/56 of the game: 26 min in a day game)
  update public.players set banked = nb, pending_base = 0, pending_since = now(), can_fire = true, inventory = inv,
         heat = 0, heat_at = now(), tilt_until = null,
         immune_until = greatest(coalesce(immune_until, now()), now() + make_interval(secs => greatest(10, g.duration_minutes * 60 / 56.0)::int))
   where id = p.id;
  update public.balls set status = 'solved', finished_at = now() where id = b.id;
  return json_build_object('banked', round(nb), 'used', round(used), 'leftover', round(leftover), 'inventory', inv);
end $$;

-- ---------- fire at someone ----------
create or replace function public._target_ball(g public.groups, tgt uuid, snd uuid, md text) returns void
language plpgsql security definer set search_path = public as $$
declare s int;
begin
  insert into public.balls(group_id, target, sender, modifier) values (g.id, tgt, snd, md);
  -- mercy rule: nominated twice in a row = immune for a while
  update public.players set streak = case when id = tgt then streak + 1 else 0 end where group_id = g.id;
  select streak into s from public.players where id = tgt;
  if s >= 2 then
    update public.players set immune_until = now() + make_interval(secs => (g.immune_hours * 3600)::int), streak = 0
     where id = tgt;
  end if;
end $$;

drop function if exists public.fire(uuid, text);
create or replace function public.fire(p_targets uuid[], p_mod text default null, p_bonus numeric default 0)
returns json language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups; t public.players; alt uuid; tid uuid; out json[] := '{}'; redirected boolean;
        n int; why text; duel boolean := coalesce(p_mod = 'quickdraw', false);
begin
  select * into p from public.players where id = auth.uid() for update;
  if not found then raise exception 'not in a game'; end if;
  if not p.can_fire then raise exception 'your barrel is empty'; end if;
  select * into g from public.groups where id = p.group_id;
  if g.deadline is not null and now() >= g.deadline then raise exception 'the round is over'; end if;
  select count(*) into n from public.players where group_id = g.id;
  if p_mod is not null then
    if coalesce((p.inventory ->> p_mod)::int, 0) < 1 then raise exception 'you have no % banked', p_mod; end if;
    update public.players set inventory = jsonb_set(inventory, array[p_mod], to_jsonb((inventory ->> p_mod)::int - 1)) where id = p.id;
  end if;
  -- gold pegs hit on the way down
  -- board result scales with the reference pot: gold pegs add up to 35% of it, grey pegs take up to 30%
  update public.players set banked = greatest(0, banked + greatest(-0.3 * g.pot_cap, least(0.35 * g.pot_cap, coalesce(p_bonus, 0)))), can_fire = false where id = p.id;
  insert into public.events(group_id, kind, actor, amount) values (g.id, 'peg', p.id, round(greatest(-0.3 * g.pot_cap, least(0.35 * g.pot_cap, coalesce(p_bonus, 0)))));
  foreach tid in array (select array(select distinct x from unnest(p_targets) x limit 2)) loop
    select * into t from public.players where id = tid and group_id = g.id;
    if not found then continue; end if;
    redirected := false; why := null;
    -- Hidden limits: at most two orbs in play (or half the players, if that's fewer), one per player, and none for
    -- anyone immune or catching their breath after a ball game. A shot that breaks a rule is quietly not delivered:
    -- the shooter sees the usual result and nobody is told.
    if not duel and ((select count(*) from public.balls where group_id = g.id and status in ('waiting','playing')) >= least(2, ceil(n / 2.0))
        or (t.id <> p.id and (coalesce(t.immune_until > now(), false)
          or exists(select 1 from public.balls where target = t.id and status in ('waiting','playing'))))) then
      out := out || json_build_object('target', t.id, 'target_name', t.name, 'redirected', false, 'asked', tid);
      continue;
    end if;
    -- a Quickdraw at someone immune goes to someone else
    if duel and t.id <> p.id and t.immune_until > now() then
      select id into alt from public.players
       where group_id = g.id and id <> p.id and id <> t.id and (immune_until is null or immune_until <= now())
       order by random() limit 1;
      if alt is not null then select * into t from public.players where id = alt; redirected := true; end if;
    end if;
    if p_mod = 'quickdraw' and t.id <> p.id then
      insert into public.duels(group_id, challenger, target, prize)
      values (g.id, p.id, t.id, greatest(50, round(((select banked from public.players where id = p.id) + t.banked) / 4)));
      insert into public.events(group_id, kind, actor) values (g.id, 'duel', p.id);
      out := out || json_build_object('target', t.id, 'target_name', t.name, 'redirected', redirected, 'asked', tid, 'duel', true);
      exit;
    end if;
    perform public._target_ball(g, t.id, p.id, case when p_mod = 'quickdraw' then null else p_mod end);
    out := out || json_build_object('target', t.id, 'target_name', t.name, 'redirected', redirected, 'asked', tid, 'why', why);
  end loop;
  return array_to_json(out);
end $$;

-- ---------- results ----------
create or replace function public.results() returns json
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups;
begin
  p := public._me();
  select * into g from public.groups where id = p.group_id;
  if g.deadline is null or now() < g.deadline then raise exception 'the round is not over yet'; end if;
  perform public._snapshot(g.id);
  return (select json_agg(json_build_object('id', id, 'name', name, 'photo', photo_path, 'avatar', avatar,
            'score', round(coalesce(final_banked, banked))) order by coalesce(final_banked, banked) desc)
          from public.players where group_id = g.id);
end $$;

-- ---------- end-of-round awards ----------
-- Each award goes to the single best (or worst) player for one stat in this round. Only awards someone actually
-- earned are returned. good = fanfare, bad = boos.
create or replace function public.awards() returns json
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups;
begin
  p := public._me();
  select * into g from public.groups where id = p.group_id;
  if g.deadline is null or now() < g.deadline then raise exception 'the round is not over yet'; end if;
  return (
    with ev as (select * from public.events e where e.group_id = g.id and e.created_at >= g.started_at and e.created_at <= g.deadline + interval '1 minute'),
    cashed as (select actor, amount, created_at,
                      created_at - coalesce(lag(created_at) over (partition by actor order by created_at), g.started_at) as gap
                 from ev where kind = 'cashed'),
    caught_any as (select count(*) n from ev where kind = 'caught'),
    stats as (
      select 'big_banker' k, true good, actor, max(amount) v from cashed group by actor
      union all select 'spamalot', true, actor, count(*) from cashed group by actor having count(*) >= 5
      union all select 'patient', true, actor, extract(epoch from max(gap)) from cashed group by actor
      union all select 'gale', true, actor, sum(amount) from cashed group by actor
      union all select 'escape', true, c.actor, count(*) from cashed c
                  where (select n from caught_any) > 0 and not exists(select 1 from ev x where x.kind = 'caught' and x.actor = c.actor) group by c.actor
      union all select 'sharpshooter', true, b.sender, count(*) from public.balls b
                  where b.group_id = g.id and b.sender is not null and b.target <> b.sender and b.opened_at is not null
                    and b.created_at >= g.started_at group by b.sender
      union all select 'truce_taker', true, actor, count(*) from ev where kind = 'truce_over' group by actor
      union all select 'scavenger', true, actor, sum(amount) from ev where kind = 'scoop' group by actor
      union all select 'speed_demon', true, actor, -min(amount) from ev where kind = 'solved' group by actor
      union all select 'shield_wall', true, actor, count(*) from ev where kind = 'shielded' group by actor
      union all select 'swordsman', true, actor, count(*) from ev where kind = 'parried' group by actor
      union all select 'jackpot', true, actor, max(amount) from ev where kind = 'jackpot' group by actor
      union all select 'peg_wizard', true, actor, max(amount) from ev where kind = 'peg' group by actor having max(amount) > 0
      union all select 'butterfingers', false, actor, count(*) from ev where kind = 'caught' group by actor
      union all select 'hot_head', false, actor, count(*) from ev where kind = 'tilt' group by actor
      union all select 'snooze', false, actor, count(*) from ev where kind = 'exploded' group by actor
      union all select 'wrecker', false, actor, count(*) from ev where kind = 'truce_broken' group by actor
      union all select 'punching_bag', false, actor, sum(amount) from ev where kind = 'gusted' group by actor
      union all select 'big_ouch', false, actor, max(amount) from ev where kind = 'ouch' group by actor
      union all select 'lost_in_space', false, actor, max(amount) from ev where kind = 'solved' group by actor
      union all select 'grey_matter', false, actor, -min(amount) from ev where kind = 'peg' group by actor having min(amount) < 0
    ),
    best as (select distinct on (k) k, good, actor, v from stats s
              where s.actor is not null and s.v is not null and exists(select 1 from public.players x where x.id = s.actor and x.group_id = g.id)
                -- fastest / slowest only mean something when at least two people played a ball game
                and (s.k not in ('speed_demon', 'lost_in_space') or (select count(distinct actor) from ev where kind = 'solved') >= 2)
              order by k, v desc, actor)
    select coalesce(json_agg(json_build_object('key', b.k, 'good', b.good, 'id', b.actor, 'name', pl.name,
             'value', case when b.k = 'speed_demon' then -b.v else round(b.v, 1) end) order by b.good desc, b.k), '[]'::json)
      from best b join public.players pl on pl.id = b.actor
  );
end $$;

-- ---------- admin (game creator) ----------
create or replace function public.admin_settings(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare me public.players; g public.groups;
begin
  me := public._me();
  select * into g from public.groups where id = me.group_id;
  if g.created_by <> me.id then raise exception 'only the game creator can change settings'; end if;
  update public.groups set
    pot_rate = coalesce((p ->> 'pot_rate')::numeric, pot_rate),
    pot_cap = coalesce((p ->> 'pot_cap')::numeric, pot_cap),
    drain_per_sec = coalesce((p ->> 'drain_per_sec')::numeric, drain_per_sec),
    wild_hours = coalesce((p ->> 'wild_hours')::numeric, wild_hours),
    stuck_hours = coalesce((p ->> 'stuck_hours')::numeric, stuck_hours),
    quiet_start = coalesce((p ->> 'quiet_start')::int, quiet_start),
    quiet_end = coalesce((p ->> 'quiet_end')::int, quiet_end)
  where id = g.id;
end $$;

-- ---------- timers: run every minute ----------
-- quiet hours in the group's time zone (only set for games of a day or longer)
create or replace function public._quiet(g public.groups) returns boolean language sql stable as $$
  select case when g.quiet_start = g.quiet_end then false
              when g.quiet_start > g.quiet_end then h >= g.quiet_start or h < g.quiet_end
              else h >= g.quiet_start and h < g.quiet_end end
    from (select extract(hour from now() at time zone coalesce(g.tz, 'Europe/London'))::int as h) x
$$;

create or replace function public.tick() returns void
language plpgsql security definer set search_path = public as $$
declare g public.groups; b public.balls; alt uuid; last_ball timestamptz;
begin
  for g in select * from public.groups where started_at is not null loop
    perform public._snapshot(g.id);
    perform public._duel_expire(g.id);
    -- truces are a live moment: one nobody claims within a minute of GO fizzles, so nobody wakes up to a jackpot
    if g.truce_target is not null and g.truce_rate > 0
       and now() > g.truce_at + make_interval(secs => (g.truce_target / g.truce_rate + 60)::int) then
      update public.groups set truce_target = null, truce_at = null, truce_rate = null where id = g.id;
      insert into public.events(group_id, kind) values (g.id, 'truce_expired');
      g.truce_target := null;
    end if;

    if now() >= g.deadline then
      update public.groups set truce_target = null, truce_rate = null where id = g.id and truce_target is not null;
      if not g.ended_notified then
        update public.groups set ended_notified = true where id = g.id;
        insert into public.events(group_id, kind) values (g.id, 'ended');
      end if;
      continue;
    end if;

    -- stuck balls go off: cost the target, then bounce to someone else
    for b in select * from public.balls where group_id = g.id
               and ((status = 'waiting' and created_at < now() - make_interval(secs => (g.stuck_hours * 3600)::int))
                 or (status = 'playing' and opened_at < now() - greatest(interval '10 minutes', make_interval(secs => (g.stuck_hours * 3600)::int)))) loop
      update public.balls set status = 'exploded', finished_at = now() where id = b.id;
      update public.players set banked = greatest(0, banked - g.stuck_penalty) where id = b.target;
      insert into public.events(group_id, kind, actor) values (g.id, 'exploded', b.target);
      -- it moves on only to someone free (no orb of their own, not immune); otherwise it's gone
      select id into alt from public.players o where o.group_id = g.id and o.id <> b.target
        and (o.immune_until is null or o.immune_until <= now())
        and not exists(select 1 from public.balls x where x.target = o.id and x.status in ('waiting','playing'))
        order by random() limit 1;
      if alt is not null then perform public._target_ball(g, alt, null, b.modifier); end if;
    end loop;
    -- the stuck clock doesn't run overnight: during quiet hours waiting orbs don't age (tick runs every minute)
    if public._quiet(g) then
      update public.balls set created_at = created_at + interval '1 minute' where group_id = g.id and status = 'waiting';
    end if;

    -- truces: about three per game, never in the last 15% and never in quiet hours (games of a day or more).
    -- The target sits above everyone's pot: 20 to 60% over the biggest pot, and at least 15% of the reference pot
    if g.truce_target is null and (select count(*) from public.players where group_id = g.id) >= 2
       and now() > g.started_at + interval '1 minute'
       and now() < g.deadline - make_interval(secs => (g.duration_minutes * 60 * 0.15)::int)
       and not public._quiet(g)
       and random() < least(0.3, 3.0 / g.duration_minutes) then
      update public.groups set truce_at = now(),
             truce_target = round((greatest(g.pot_cap * 0.15,
               (select coalesce(max(public._pending(p, g)), 0) from public.players p where p.group_id = g.id) * (1.2 + random() * 0.4))) / 10) * 10,
             truce_rate = null
       where id = g.id;
      -- the meter reaches the target somewhere between 6 and 20 seconds
      update public.groups set truce_rate = truce_target / (6 + random() * 14) where id = g.id;
      insert into public.events(group_id, kind) values (g.id, 'truce');
    end if;

    -- wild orbs: top up to one less than the orb limit (always at least one), leaving room for players' shots;
    -- one new drop per wild_hours at most
    if (select count(*) from public.players where group_id = g.id) >= 2
       and (select count(*) from public.balls where group_id = g.id and status in ('waiting','playing'))
           < greatest(1, least(2, ceil((select count(*) from public.players where group_id = g.id) / 2.0)) - 1) then
      select coalesce(max(created_at), g.created_at - interval '1 day') into last_ball from public.balls where group_id = g.id and sender is null;
      if last_ball < now() - make_interval(secs => (g.wild_hours * 3600)::int) then
        select p.id into alt from public.players p where p.group_id = g.id
          and (p.immune_until is null or p.immune_until <= now())
          and not exists(select 1 from public.balls bl where bl.target = p.id and bl.status in ('waiting','playing'))
          -- hot seat (or tilted): several times more likely to be picked
          order by random() * case when public._hot(p, g) then 0.25 else 1 end limit 1;
        if alt is not null then perform public._target_ball(g, alt, null, null); end if;
      end if;
    end if;
  end loop;
end $$;

-- ---------- restart: the same players go back to the lobby with fresh scores ----------
create or replace function public._reset_group(gid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from public.balls where group_id = gid;
  delete from public.duels where group_id = gid;
  update public.groups set started_at = null, deadline = null, lock_at = null, truce_target = null, truce_at = null, truce_rate = null, house_tray = 0,
         snapshot_done = false, ended_notified = false where id = gid;
  perform public._apply_speed(gid);
  update public.players set banked = 0, final_banked = null, pending_base = 0, pending_since = now(),
         can_fire = false, inventory = '{}'::jsonb, immune_until = null, streak = 0, ready = false, slot_spins = 0, icon_run = null, icon_run_n = 0, shields = 0, shield_wear = 0, sword = 0, heat = 0, heat_at = null, tilt_until = null
   where group_id = gid;
  insert into public.events(group_id, kind) values (gid, 'ready');
end $$;

create or replace function public.reset_to_lobby() returns void
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups;
begin
  p := public._me();
  select * into g from public.groups where id = p.group_id;
  if g.started_at is null then return; end if;   -- someone already took everyone back to the lobby
  if g.created_by <> p.id and not coalesce(now() >= g.deadline, false) then
    raise exception 'only the game creator can restart a game that is still running';
  end if;
  perform public._reset_group(g.id);
end $$;

-- ---------- icons on the cash-in screen and the slot machine ----------
create or replace function public._icon_value(k text) returns int language sql immutable as $$
  select case k when 'diamond' then 100 when 'seven' then 75 when 'crown' then 60 when 'bar' then 50 when 'barblue' then 50
    when 'bell' then 40 when 'star' then 35 when 'horseshoe' then 30 when 'clover' then 30 when 'heart' then 25 when 'cherry' then 20
    when 'melon' then 15 when 'grapes' then 15 when 'orange' then 10 when 'lemon' then 10 when 'coin' then 10
    when 'shield' then 30 when 'sword' then 30 else 0 end
$$;

-- one reel: cherries and lemons common, diamonds rare (weights 6,6,5,5,4,3,2,1 out of 32)
create or replace function public._reel() returns text language plpgsql volatile as $$
declare r numeric := random() * 32;
begin
  if r < 6 then return 'cherry'; elsif r < 12 then return 'lemon'; elsif r < 17 then return 'orange';
  elsif r < 22 then return 'grapes'; elsif r < 26 then return 'bell'; elsif r < 29 then return 'bar';
  elsif r < 31 then return 'seven'; else return 'diamond'; end if;
end $$;

-- tapping an icon pays its value into banked, and has a 1 in 14 chance of starting the slot machine
-- with one spin per icon left on the player's pile
create or replace function public.tap_icon(p_icon text, p_pile int default 0) returns json
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups; v int; run int; triple boolean := false;
begin
  select * into p from public.players where id = auth.uid() for update;
  if not found then raise exception 'not in a game'; end if;
  select * into g from public.groups where id = p.group_id;
  if g.started_at is null or now() >= g.deadline then return json_build_object('points', 0, 'slot_spins', p.slot_spins); end if;
  if p.last_icon_at > now() - interval '0.6 seconds' then return json_build_object('points', 0, 'slot_spins', p.slot_spins); end if;
  v := public._icon_value(p_icon);
  if v = 0 then return json_build_object('points', 0, 'slot_spins', p.slot_spins); end if;
  -- three of the same icon tapped in a row pays 1000
  if p.icon_run = p_icon then run := p.icon_run_n + 1; else run := 1; end if;
  if run >= 3 then v := v + 1000; triple := true; end if;
  update public.players set banked = banked + v, last_icon_at = now(),
    icon_run = case when triple then null else p_icon end, icon_run_n = case when triple then 0 else run end where id = p.id;
  if triple then insert into public.events(group_id, kind, actor, amount) values (g.id, 'jackpot', p.id, v); end if;
  -- three of your own avatar's suit earns a sword (you can only hold one)
  if triple and p.avatar is not null and p_icon = public._avatar_icon(p.avatar) and not public._has_sword(p) then
    update public.players set sword = 1, sword_at = now(),
           sword_until = now() + greatest(interval '5 minutes', (g.deadline - now()) * 0.1) where id = p.id;
    insert into public.events(group_id, kind, actor) values (g.id, 'sword_won', p.id);
  end if;
  if p.slot_spins = 0 and random() < 1.0 / 14 then
    update public.players set slot_spins = greatest(1, least(9, coalesce(p_pile, 0))) where id = p.id;
  end if;
  select * into p from public.players where id = p.id;
  return json_build_object('points', v, 'slot_spins', p.slot_spins, 'banked', round(p.banked), 'run', case when triple then 3 else run end, 'triple', triple, 'sword', case when public._has_sword(p) then 1 else 0 end,
                           'sword_left', greatest(0, round(extract(epoch from p.sword_until - now()))), 'sword_total', round(extract(epoch from p.sword_until - p.sword_at)));
end $$;

create or replace function public.slot_spin() returns json
language plpgsql security definer set search_path = public as $$
declare p public.players; g public.groups; r1 text; r2 text; r3 text; pay int := 0;
begin
  select * into p from public.players where id = auth.uid() for update;
  if not found then raise exception 'not in a game'; end if;
  select * into g from public.groups where id = p.group_id;
  if p.slot_spins < 1 then raise exception 'no spins left'; end if;
  if g.deadline is not null and now() >= g.deadline then
    update public.players set slot_spins = 0 where id = p.id; raise exception 'the round is over';
  end if;
  -- 1 in 10 spins lands three shields: no points, but you gain a shield
  if random() < 0.1 then
    update public.players set shields = shields + 1, slot_spins = slot_spins - 1 where id = p.id;
    insert into public.events(group_id, kind, actor) values (g.id, 'shield_won', p.id);
    return json_build_object('reels', json_build_array('shield', 'shield', 'shield'), 'payout', 0, 'shield', true,
                             'shields', p.shields + 1, 'spins_left', p.slot_spins - 1, 'banked', round(p.banked));
  end if;
  r1 := public._reel(); r2 := public._reel(); r3 := public._reel();
  if r1 = r2 and r2 = r3 then
    pay := case r1 when 'diamond' then 1000 when 'seven' then 500 when 'bar' then 250 when 'bell' then 150
                   when 'grapes' then 100 when 'orange' then 80 when 'cherry' then 80 else 60 end;
  elsif r1 = r2 or r1 = r3 then pay := public._icon_value(r1) * 2;
  elsif r2 = r3 then pay := public._icon_value(r2) * 2;
  elsif 'cherry' in (r1, r2, r3) then pay := 10;
  end if;
  pay := pay * 10;   -- slot wins are worth ten times the table above
  update public.players set banked = banked + pay, slot_spins = slot_spins - 1 where id = p.id;
  if r1 = r2 and r2 = r3 then insert into public.events(group_id, kind, actor, amount) values (g.id, 'jackpot', p.id, pay); end if;
  return json_build_object('reels', json_build_array(r1, r2, r3), 'payout', pay, 'spins_left', p.slot_spins - 1, 'banked', round(p.banked + pay), 'shields', p.shields);
end $$;

-- ---------- move running games onto the new defaults ----------
alter table public.groups alter column pot_rate set default 120;
alter table public.groups alter column wild_hours set default 0.25;
update public.groups set pot_rate = 120 where pot_rate = 40;
update public.groups set wild_hours = 0.25 where wild_hours = 6;

-- ---------- permissions ----------
revoke all on all tables in schema public from anon, authenticated;
grant select on public.events to authenticated;
revoke execute on all functions in schema public from public, anon;
grant execute on function public.awards(), public.set_expected(int), public.set_avatar(text), public.test_push(), public.create_group(text, text, int), public.set_ready(boolean), public.start_now(), public.set_duration(int), public.reset_to_lobby(), public.duel_respond(boolean), public.duel_tap(), public.tap_icon(text, int), public.slot_spin(), public.join_group(text, text), public.leave_group(),
  public.set_profile(text, text), public.save_push(text, text, text), public.my_state(), public.cash_in(),
  public.finish_ball(uuid, numeric, int, numeric, jsonb), public.fire(uuid[], text, numeric), public.results(),
  public.admin_settings(jsonb), public._my_group() to authenticated;

-- tidy up: nobody keeps more than one orb waiting (from before the one-orb rule)
delete from public.balls b where b.status = 'waiting' and exists(
  select 1 from public.balls o where o.target = b.target and o.id <> b.id
     and (o.status = 'playing' or (o.status = 'waiting' and (o.created_at, o.id) < (b.created_at, b.id))));

-- tidy up: never more than the orb limit in play (keep the oldest; a ball being played is never removed)
delete from public.balls b where b.status = 'waiting' and (
  select count(*) from public.balls o where o.group_id = b.group_id and o.status in ('waiting','playing')
     and (o.status = 'playing' or (o.created_at, o.id) < (b.created_at, b.id)))
  >= least(2, ceil((select count(*) from public.players p where p.group_id = b.group_id) / 2.0));

-- anyone without a card (from before avatars) gets a free one
do $$ declare r record; begin
  for r in select id, group_id from public.players where avatar is null or not public._avatar_ok(avatar) loop
    update public.players set avatar = public._free_avatar(r.group_id) where id = r.id;
  end loop;
end $$;

-- swords earned before they started running out get the standard 10% from now
update public.players p set sword_at = now(), sword_until = now() + greatest(interval '5 minutes', (g.deadline - now()) * 0.1)
  from public.groups g where g.id = p.group_id and p.sword > 0 and p.sword_until is null and g.deadline > now();
