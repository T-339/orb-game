-- Supabase platform pieces: secrets table, photo storage, live events, timers.
-- __REF__ is replaced with the project ref by the deploy workflow.

create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;

grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;

create table if not exists public.app_secrets(key text primary key, value text not null);
alter table public.app_secrets enable row level security;
revoke all on public.app_secrets from anon, authenticated;
grant all on public.app_secrets to service_role;
insert into public.app_secrets values ('cron_secret', md5(random()::text || clock_timestamp()::text) || md5(random()::text))
  on conflict (key) do nothing;

create or replace function public.vapid_public() returns text
language sql stable security definer set search_path = public as $$
  select value from public.app_secrets where key = 'vapid_public'
$$;
grant execute on function public.vapid_public() to anon, authenticated;

-- ---------- photos: each player writes <their id>.jpg; players see their own group's photos ----------
insert into storage.buckets(id, name, public) values ('photos', 'photos', false) on conflict (id) do nothing;

create or replace function public._photo_ok(p_name text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.players me join public.players them on them.group_id = me.group_id
                where me.id = auth.uid() and them.id::text || '.jpg' = p_name)
$$;
grant execute on function public._photo_ok(text) to authenticated;

drop policy if exists "orb photo insert" on storage.objects;
drop policy if exists "orb photo update" on storage.objects;
drop policy if exists "orb photo read" on storage.objects;
create policy "orb photo insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and name = auth.uid()::text || '.jpg');
create policy "orb photo update" on storage.objects for update to authenticated
  using (bucket_id = 'photos' and name = auth.uid()::text || '.jpg');
create policy "orb photo read" on storage.objects for select to authenticated
  using (bucket_id = 'photos' and public._photo_ok(name));

-- ---------- live events in the app ----------
do $$ begin
  alter publication supabase_realtime add table public.events;
exception when duplicate_object then null;
end $$;

-- ---------- timers ----------
select cron.unschedule(jobname) from cron.job where jobname in ('orb-tick', 'orb-push');
select cron.schedule('orb-tick', '* * * * *', $job$ select public.tick() $job$);
select cron.schedule('orb-push', '* * * * *', $job$
  select net.http_post(
    url := 'https://__REF__.supabase.co/functions/v1/push',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-cron-secret', (select value from public.app_secrets where key = 'cron_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000)
  where exists(select 1 from public.events where not pushed)
$job$);
