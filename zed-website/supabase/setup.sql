-- ZED: run this ONCE in Supabase > SQL Editor > New query > Run.
create table if not exists public.profiles(
  id uuid primary key references auth.users on delete cascade,
  email text, full_name text default '',
  zed_id text unique not null default ('ZED-'||upper(substr(md5(random()::text||clock_timestamp()::text),1,6))),
  access_status text not null default 'inactive' check (access_status in ('inactive','active','suspended')),
  plan text not null default 'standard' check (plan in ('standard','free','restricted')),
  access_until timestamptz, price_override numeric, notes text,
  ref_code text unique not null default lower(substr(md5(random()::text||clock_timestamp()::text),1,8)),
  ref_disabled boolean not null default false, referred_by text,
  created_at timestamptz default now());
create table if not exists public.admins(user_id uuid primary key references auth.users on delete cascade);
create table if not exists public.settings(key text primary key, value jsonb not null);
create table if not exists public.audit_log(id bigserial primary key, at timestamptz default now(), actor text, target text, action text, detail jsonb);
create table if not exists public.payment_requests(id bigserial primary key, user_id uuid references public.profiles on delete cascade, amount numeric, method text, reference text, status text not null default 'pending' check (status in ('pending','approved','rejected')), created_at timestamptz default now(), handled_at timestamptz);
create table if not exists public.codes(code text primary key, plan text not null default 'free' check (plan in ('standard','free','restricted')), days int, max_uses int not null default 1, uses int not null default 0, active boolean not null default true, created_at timestamptz default now());
create table if not exists public.announcements(id bigserial primary key, title text, body text, audience text default 'all', created_at timestamptz default now());
create table if not exists public.releases(id bigserial primary key, version text, url text, sha256 text, notes text, active boolean not null default true, created_at timestamptz default now());

insert into public.settings(key,value) values
 ('standard_price','10'),('founder_email','""'),('download_url','""'),
 ('enforcement','true'),('maintenance','false'),('restricted_note','"Restricted plan: core assistant only."')
on conflict (key) do nothing;

create or replace function public.is_admin() returns boolean language sql stable security definer set search_path=public as
$$ select exists(select 1 from public.admins where user_id=auth.uid()) $$;

create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into public.profiles(id,email,full_name,referred_by) values(new.id,new.email,coalesce(new.raw_user_meta_data->>'full_name',''),
   (select ref_code from public.profiles where ref_code=lower(new.raw_user_meta_data->>'ref') and not ref_disabled));
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

alter table public.profiles enable row level security;
alter table public.admins enable row level security;
alter table public.settings enable row level security;
alter table public.audit_log enable row level security;
alter table public.payment_requests enable row level security;
alter table public.codes enable row level security;
alter table public.announcements enable row level security;
alter table public.releases enable row level security;

create policy p_sel on public.profiles for select using (id=auth.uid() or public.is_admin());
create policy pay_sel on public.payment_requests for select using (user_id=auth.uid() or public.is_admin());
create policy pay_ins on public.payment_requests for insert with check (user_id=auth.uid() and status='pending');
create policy ann_sel on public.announcements for select to authenticated using (true);
create policy ann_adm on public.announcements for all using (public.is_admin()) with check (public.is_admin());
create policy cod_adm on public.codes for all using (public.is_admin()) with check (public.is_admin());
create policy rel_adm on public.releases for all using (public.is_admin()) with check (public.is_admin());
create policy set_adm on public.settings for all using (public.is_admin()) with check (public.is_admin());
create policy aud_sel on public.audit_log for select using (public.is_admin());
create policy adm_sel on public.admins for select using (public.is_admin());

create or replace function public.public_settings() returns jsonb language sql stable security definer set search_path=public as $$
 select jsonb_build_object(
  'price',(select value from settings where key='standard_price'),
  'founder_email',(select value from settings where key='founder_email'),
  'download_url',(select value from settings where key='download_url'),
  'enforcement',(select value from settings where key='enforcement'),
  'maintenance',(select value from settings where key='maintenance'),
  'restricted_note',(select value from settings where key='restricted_note'),
  'latest',(select to_jsonb(r)-'id' from releases r where r.active order by r.id desc limit 1)) $$;
grant execute on function public.public_settings() to anon, authenticated;

create or replace function public.admin_update_user(uid uuid, patch jsonb, act text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  update public.profiles set
    access_status=coalesce(patch->>'access_status',access_status),
    plan=coalesce(patch->>'plan',plan),
    access_until=case when patch ? 'access_until' then nullif(patch->>'access_until','')::timestamptz else access_until end,
    price_override=case when patch ? 'price_override' then nullif(patch->>'price_override','')::numeric else price_override end,
    ref_disabled=coalesce((patch->>'ref_disabled')::boolean,ref_disabled),
    notes=case when patch ? 'notes' then patch->>'notes' else notes end
  where id=uid;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),(select email from public.profiles where id=uid),act,patch);
end $$;

create or replace function public.admin_decide_payment(pid bigint, approve boolean, days int) returns void language plpgsql security definer set search_path=public as $$
declare r public.payment_requests;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into r from public.payment_requests where id=pid and status='pending';
  if not found then raise exception 'Already handled'; end if;
  update public.payment_requests set status=case when approve then 'approved' else 'rejected' end, handled_at=now() where id=pid;
  if approve then
    update public.profiles set access_status='active', plan='standard', access_until=greatest(coalesce(access_until,now()),now())+make_interval(days=>days) where id=r.user_id;
  end if;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),(select email from public.profiles where id=r.user_id),case when approve then 'payment_approved' else 'payment_rejected' end,jsonb_build_object('amount',r.amount,'days',days,'reference',r.reference));
end $$;

create or replace function public.admin_set_setting(k text, v jsonb) returns void language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  insert into public.settings(key,value) values(k,v) on conflict (key) do update set value=excluded.value;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),k,'setting_changed',jsonb_build_object('value',v));
end $$;

create or replace function public.admin_stats() returns jsonb language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return (select jsonb_build_object(
   'registered',count(*),
   'active',count(*) filter (where access_status='active' and (access_until is null or access_until>now())),
   'paying',count(*) filter (where access_status='active' and plan='standard' and (access_until is null or access_until>now())),
   'free',count(*) filter (where access_status='active' and plan in ('free','restricted') and (access_until is null or access_until>now())),
   'expired',count(*) filter (where access_status='active' and access_until<=now()),
   'suspended',count(*) filter (where access_status='suspended'),
   'referrals',count(*) filter (where referred_by is not null),
   'pending_payments',(select count(*) from public.payment_requests where status='pending'),
   'revenue',coalesce((select sum(amount) from public.payment_requests where status='approved'),0)) from public.profiles);
end $$;

-- A customer redeems a ZED token / free-access code: access turns on automatically.
create or replace function public.redeem_code(c text) returns jsonb language plpgsql security definer set search_path=public as $$
declare k public.codes; em text;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if exists(select 1 from public.profiles where id=auth.uid() and access_status='suspended') then raise exception 'This account is suspended'; end if;
  select * into k from public.codes where code=upper(trim(c)) and active and uses<max_uses;
  if not found then raise exception 'Invalid or used-up code'; end if;
  update public.codes set uses=uses+1 where code=k.code;
  update public.profiles set access_status='active', plan=k.plan,
    access_until=case when k.days is null then null else greatest(coalesce(access_until,now()),now())+make_interval(days=>k.days) end where id=auth.uid();
  select email into em from public.profiles where id=auth.uid();
  insert into public.audit_log(actor,target,action,detail) values(em,em,'redeem_code',jsonb_build_object('code',k.code,'plan',k.plan,'days',k.days));
  return jsonb_build_object('plan',k.plan,'days',k.days);
end $$;
