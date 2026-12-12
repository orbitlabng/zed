-- ZED website upgrade 12: tiers General / Pro / Pro Max, any AI company's key, free "Try Z" preview, per-tier app builds.
-- Run ONCE in Supabase > SQL Editor, AFTER every earlier upgrade file (including fix-ai-gate.sql).

-- 1. Tier names: basic -> general, plus and pro_plus -> pro_max
alter table public.profiles drop constraint if exists profiles_tier_check;
alter table public.deals drop constraint if exists deals_tier_check;
update public.profiles set tier='general' where tier='basic';
update public.profiles set tier='pro_max' where tier in ('plus','pro_plus');
update public.deals set tier='general' where tier='basic';
update public.deals set tier='pro_max' where tier in ('plus','pro_plus');
alter table public.profiles alter column tier set default 'general';
alter table public.profiles add constraint profiles_tier_check check (tier in ('general','pro','pro_max'));
alter table public.deals add constraint deals_tier_check check (tier in ('general','pro','pro_max'));

insert into public.settings(key,value) values
 ('tier_limits','{"general":100,"pro":400,"pro_max":1000}'::jsonb),
 ('try_daily_limit','5'::jsonb)
on conflict (key) do update set value=excluded.value;

-- 2. Any AI company's key. Provider is detected from the key when left blank.
alter table public.api_keys add column if not exists provider text;
alter table public.api_keys add column if not exists base_url text;
alter table public.api_keys add column if not exists default_model text;

-- 3. Credit gate (same behaviour as fix-ai-gate.sql, new tier names)
create or replace function public.ai_gate(uid uuid, cost int) returns jsonb language plpgsql security definer set search_path=public as $$
declare p public.profiles; etier text; lim int; u int; own text; d date:=(now() at time zone 'Africa/Lagos')::date; adm boolean;
begin
  select * into p from public.profiles where id=uid;
  if not found then raise exception 'No account'; end if;
  adm:=exists(select 1 from public.admins where user_id=uid);
  if p.access_status='suspended' then raise exception 'Your account is suspended'; end if;
  if not adm and (select value from public.settings where key='maintenance')='true'::jsonb then raise exception 'ZED is under maintenance'; end if;
  etier:=case when p.tier<>'general' and p.access_status='active' and (p.access_until is null or p.access_until>now()) then p.tier else 'general' end;
  if etier<>'general' then
    select key into own from public.user_keys where user_id=uid;
    if own is not null then return jsonb_build_object('pool','own','key',own,'remaining',null); end if;
  end if;
  lim:=coalesce((select (value->>etier)::int from public.settings where key='tier_limits'),100);
  insert into public.usage_daily(user_id,day,used) values(uid,d,0) on conflict do nothing;
  update public.usage_daily set used=used+cost where user_id=uid and day=d and used+cost<=lim returning used into u;
  if u is null then raise exception 'Your daily credits are finished. They reset at midnight (Lagos time). Upgrade your plan for more.'; end if;
  return jsonb_build_object('pool',case when etier='general' then 'basic' else 'pro' end,'remaining',lim-u);
end $$;

create or replace function public.my_ai_status() returns jsonb language plpgsql security definer set search_path=public as $$
declare p public.profiles; etier text; lim int; u int;
begin
  select * into p from public.profiles where id=auth.uid();
  if not found then return '{}'::jsonb; end if;
  etier:=case when p.tier<>'general' and p.access_status='active' and (p.access_until is null or p.access_until>now()) then p.tier else 'general' end;
  lim:=coalesce((select (value->>etier)::int from public.settings where key='tier_limits'),100);
  select used into u from public.usage_daily where user_id=auth.uid() and day=(now() at time zone 'Africa/Lagos')::date;
  u:=coalesce(u,0);
  return jsonb_build_object('tier',etier,'limit',lim,'used',u,'remaining',greatest(lim-u,0),'own_key',etier<>'general' and exists(select 1 from public.user_keys where user_id=auth.uid()));
end $$;

-- 4. Key picker now also returns the company details of the key
drop function if exists public.ai_pick_key(text,bigint[]);
create or replace function public.ai_pick_key(pl text, skips bigint[]) returns table(id bigint, key text, provider text, base_url text, default_model text) language sql security definer set search_path=public as $$
  update public.api_keys set last_used=now(), uses=uses+1
  where api_keys.id=(select a.id from public.api_keys a where a.pool=pl and a.active and (a.cooldown_until is null or a.cooldown_until<now()) and not (a.id=any(skips)) order by a.last_used nulls first limit 1 for update skip locked)
  returning api_keys.id, api_keys.key, api_keys.provider, api_keys.base_url, api_keys.default_model $$;
revoke execute on function public.ai_pick_key(text,bigint[]) from public, anon, authenticated;
grant execute on function public.ai_pick_key(text,bigint[]) to service_role;

-- 5. Free "Try Z" preview: no sign-up, a few messages per day per visitor (IP is hashed, never stored raw)
create table if not exists public.try_usage(h text not null, day date not null, used int not null default 0, primary key(h,day));
alter table public.try_usage enable row level security;
create or replace function public.try_gate(hh text, lim int) returns int language plpgsql security definer set search_path=public as $$
declare d date:=(now() at time zone 'Africa/Lagos')::date; u int;
begin
  insert into public.try_usage(h,day,used) values(hh,d,0) on conflict do nothing;
  update public.try_usage set used=used+1 where h=hh and day=d and used<lim returning used into u;
  if u is null then return -1; end if;
  return lim-u;
end $$;
revoke execute on function public.try_gate(text,int) from public, anon, authenticated;
grant execute on function public.try_gate(text,int) to service_role;

-- 6. Per-tier app builds: admin drops a General, Pro or Pro Max build; each customer gets their own tier's build
create table if not exists public.app_builds(id bigserial primary key, tier text not null check (tier in ('general','pro','pro_max')), version text not null, file_url text not null, notes text, published boolean not null default false, created_at timestamptz default now());
alter table public.app_builds enable row level security;
drop policy if exists ab_adm on public.app_builds;
create policy ab_adm on public.app_builds for all using (public.is_admin()) with check (public.is_admin());
create or replace function public.my_build() returns table(version text, file_url text, notes text) language sql stable security definer set search_path=public as $$
  select b.version, b.file_url, b.notes from public.app_builds b join public.profiles p on p.id=auth.uid()
  where b.published and b.tier=p.tier order by b.id desc limit 1 $$;
grant execute on function public.my_build() to authenticated;
