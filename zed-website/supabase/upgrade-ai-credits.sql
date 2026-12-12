-- ZED upgrade 1: AI key pool, daily credits per plan tier, custom ZED requests, reviews.
-- Run ONCE in Supabase > SQL Editor (after setup.sql).
alter table public.profiles add column if not exists tier text not null default 'basic' check (tier in ('basic','pro','plus','pro_plus'));
create table if not exists public.api_keys(id bigserial primary key, label text, pool text not null default 'basic' check (pool in ('basic','pro')), key text not null, active boolean not null default true, cooldown_until timestamptz, last_used timestamptz, uses bigint not null default 0, errors int not null default 0, last_error text, created_at timestamptz default now());
create table if not exists public.user_keys(user_id uuid primary key references auth.users on delete cascade, key text not null);
create table if not exists public.usage_daily(user_id uuid references auth.users on delete cascade, day date, used int not null default 0, primary key(user_id,day));
create table if not exists public.custom_requests(id bigserial primary key, user_id uuid references public.profiles on delete cascade, title text, details text, status text not null default 'new' check (status in ('new','in_progress','delivered','declined')), download_url text, admin_note text, created_at timestamptz default now());
create table if not exists public.reviews(id bigserial primary key, user_id uuid references public.profiles on delete cascade, stars int check (stars between 1 and 5), body text, approved boolean not null default false, created_at timestamptz default now());
alter table public.api_keys enable row level security;   -- no policies: browsers can never read keys
alter table public.user_keys enable row level security;
alter table public.usage_daily enable row level security;
alter table public.custom_requests enable row level security;
alter table public.reviews enable row level security;
create policy cr_sel on public.custom_requests for select using (user_id=auth.uid() or public.is_admin());
create policy cr_ins on public.custom_requests for insert with check (user_id=auth.uid() and status='new' and download_url is null);
create policy cr_adm on public.custom_requests for all using (public.is_admin()) with check (public.is_admin());
create policy rv_sel on public.reviews for select using (user_id=auth.uid() or public.is_admin());
create policy rv_ins on public.reviews for insert with check (user_id=auth.uid() and approved=false);
create policy rv_adm on public.reviews for all using (public.is_admin()) with check (public.is_admin());
insert into public.settings(key,value) values
 ('tier_limits','{"basic":100,"pro":400,"plus":1000,"pro_plus":3000}'),
 ('ai_models','{"gemini-2.5-flash":1,"gemini-2.5-pro":4}')
on conflict (key) do nothing;

create or replace function public.admin_update_user(uid uuid, patch jsonb, act text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  update public.profiles set
    access_status=coalesce(patch->>'access_status',access_status),
    plan=coalesce(patch->>'plan',plan),
    tier=coalesce(patch->>'tier',tier),
    access_until=case when patch ? 'access_until' then nullif(patch->>'access_until','')::timestamptz else access_until end,
    price_override=case when patch ? 'price_override' then nullif(patch->>'price_override','')::numeric else price_override end,
    ref_disabled=coalesce((patch->>'ref_disabled')::boolean,ref_disabled),
    notes=case when patch ? 'notes' then patch->>'notes' else notes end
  where id=uid;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),(select email from public.profiles where id=uid),act,patch);
end $$;

-- Admin: manage the shared key pool (keys are never returned in full)
create or replace function public.admin_add_keys(p text, ks text[]) returns void language plpgsql security definer set search_path=public as $$
declare k text;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  foreach k in array ks loop
    if length(trim(k))>=20 then insert into public.api_keys(label,pool,key) values('key '||right(trim(k),4),p,trim(k)); end if;
  end loop;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),p,'keys_added',jsonb_build_object('count',array_length(ks,1)));
end $$;
create or replace function public.admin_list_keys() returns jsonb language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id',id,'pool',pool,'active',active,'cooldown_until',cooldown_until,'uses',uses,'errors',errors,'last_error',last_error,'tail',right(key,4)) order by id),'[]'::jsonb) from public.api_keys);
end $$;
create or replace function public.admin_key_toggle(kid bigint, flag boolean) returns void language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  update public.api_keys set active=flag, cooldown_until=null where id=kid;
end $$;
create or replace function public.admin_key_delete(kid bigint) returns void language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  delete from public.api_keys where id=kid;
end $$;

-- Customer: own key (Pro and above) and credit status
create or replace function public.set_my_key(k text) returns void language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if (select tier from public.profiles where id=auth.uid())='basic' then raise exception 'Upgrade to Pro to add your own key'; end if;
  if length(trim(k))<20 then raise exception 'That does not look like an API key'; end if;
  insert into public.user_keys(user_id,key) values(auth.uid(),trim(k)) on conflict (user_id) do update set key=excluded.key;
end $$;
create or replace function public.clear_my_key() returns void language sql security definer set search_path=public as $$ delete from public.user_keys where user_id=auth.uid() $$;
create or replace function public.my_ai_status() returns jsonb language plpgsql security definer set search_path=public as $$
declare t text; lim int; u int;
begin
  select tier into t from public.profiles where id=auth.uid();
  if t is null then return '{}'::jsonb; end if;
  lim:=coalesce((select (value->>t)::int from public.settings where key='tier_limits'),100);
  select used into u from public.usage_daily where user_id=auth.uid() and day=(now() at time zone 'Africa/Lagos')::date;
  u:=coalesce(u,0);
  return jsonb_build_object('tier',t,'limit',lim,'used',u,'remaining',greatest(lim-u,0),'own_key',t<>'basic' and exists(select 1 from public.user_keys where user_id=auth.uid()));
end $$;
create or replace function public.public_reviews() returns jsonb language sql stable security definer set search_path=public as $$
  select coalesce(jsonb_agg(x),'[]'::jsonb) from (select r.stars, r.body, split_part(coalesce(nullif(p.full_name,''),'ZED user'),' ',1) as name from public.reviews r join public.profiles p on p.id=r.user_id where r.approved order by r.id desc limit 12) x $$;
grant execute on function public.public_reviews() to anon, authenticated;

-- Server-only functions used by the zed-ai Edge Function (blocked for browsers)
create or replace function public.ai_gate(uid uuid, cost int) returns jsonb language plpgsql security definer set search_path=public as $$
declare p public.profiles; lim int; u int; own text; d date:=(now() at time zone 'Africa/Lagos')::date; adm boolean;
begin
  select * into p from public.profiles where id=uid;
  if not found then raise exception 'No account'; end if;
  adm:=exists(select 1 from public.admins where user_id=uid);
  if p.access_status='suspended' then raise exception 'Your account is suspended'; end if;
  if not adm and (select value from public.settings where key='maintenance')='true'::jsonb then raise exception 'ZED is under maintenance'; end if;
  if not adm and (select value from public.settings where key='enforcement')='true'::jsonb and not (p.access_status='active' and (p.access_until is null or p.access_until>now())) then raise exception 'Your access is not active'; end if;
  if p.tier<>'basic' then
    select key into own from public.user_keys where user_id=uid;
    if own is not null then return jsonb_build_object('pool','own','key',own,'remaining',null); end if;
  end if;
  lim:=coalesce((select (value->>p.tier)::int from public.settings where key='tier_limits'),100);
  insert into public.usage_daily(user_id,day,used) values(uid,d,0) on conflict do nothing;
  update public.usage_daily set used=used+cost where user_id=uid and day=d and used+cost<=lim returning used into u;
  if u is null then raise exception 'Your daily credits are finished. They reset at midnight (Lagos time). Upgrade your plan for more.'; end if;
  return jsonb_build_object('pool',case when p.tier='basic' then 'basic' else 'pro' end,'remaining',lim-u);
end $$;
create or replace function public.ai_refund(uid uuid, cost int) returns void language sql security definer set search_path=public as $$
  update public.usage_daily set used=greatest(used-cost,0) where user_id=uid and day=(now() at time zone 'Africa/Lagos')::date $$;
create or replace function public.ai_pick_key(pl text, skips bigint[]) returns table(id bigint, key text) language sql security definer set search_path=public as $$
  update public.api_keys set last_used=now(), uses=uses+1
  where api_keys.id=(select a.id from public.api_keys a where a.pool=pl and a.active and (a.cooldown_until is null or a.cooldown_until<now()) and not (a.id=any(skips)) order by a.last_used nulls first limit 1 for update skip locked)
  returning api_keys.id, api_keys.key $$;
create or replace function public.ai_key_fail(kid bigint, secs int, err text, disable_it boolean) returns void language sql security definer set search_path=public as $$
  update public.api_keys set errors=errors+1, last_error=err, cooldown_until=case when secs>0 then now()+make_interval(secs=>secs) else cooldown_until end, active=case when disable_it then false else active end where id=kid $$;
revoke execute on function public.ai_gate(uuid,int) from public, anon, authenticated;
revoke execute on function public.ai_refund(uuid,int) from public, anon, authenticated;
revoke execute on function public.ai_pick_key(text,bigint[]) from public, anon, authenticated;
revoke execute on function public.ai_key_fail(bigint,int,text,boolean) from public, anon, authenticated;
grant execute on function public.ai_gate(uuid,int), public.ai_refund(uuid,int), public.ai_pick_key(text,bigint[]), public.ai_key_fail(bigint,int,text,boolean) to service_role;
