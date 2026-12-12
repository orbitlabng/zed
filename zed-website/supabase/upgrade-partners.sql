-- ZED upgrade 4: open partner types, partner dashboard (link taps, referrals, commission, payouts),
-- partner downloads and news by group, partner suspend/remove, offer expiry.
-- Run ONCE in Supabase > SQL Editor, AFTER 12-UPGRADE-SQL-deals.sql.

-- 1. Open deal types
alter table public.deals drop constraint if exists deals_kind_check;
alter table public.deals add constraint deals_kind_check check (kind in ('hotel','business','creator','affiliate','school','ngo','agency','event','developer','professional','other'));
alter table public.deals add column if not exists commission_pct numeric not null default 0 check (commission_pct>=0 and commission_pct<=100);
alter table public.deals add column if not exists commission_months int not null default 12 check (commission_months>=1);
alter table public.deals add column if not exists offer_expires timestamptz;
alter table public.deals add column if not exists suspended boolean not null default false;
alter table public.deal_requests add column if not exists audience text;
alter table public.deal_requests add column if not exists links text;

-- 2. New tables
create table if not exists public.ref_clicks(id bigserial primary key, code text not null, at timestamptz not null default now());
create index if not exists ref_clicks_code on public.ref_clicks(code);
create table if not exists public.commissions(id bigserial primary key, deal_id bigint references public.deals on delete cascade, referred_user uuid, payment_id bigint unique, amount_usd numeric not null, status text not null default 'accrued' check (status in ('accrued','requested','paid','void')), payout_id bigint, available_at timestamptz not null, created_at timestamptz default now());
create table if not exists public.payouts(id bigserial primary key, deal_id bigint references public.deals on delete cascade, amount_usd numeric not null, status text not null default 'requested' check (status in ('requested','paid','rejected')), requested_at timestamptz default now(), paid_at timestamptz, reference text);
create table if not exists public.partner_assets(id bigserial primary key, scope text not null default 'all' check (scope in ('all','kind')), kind text, title text not null, version text, url text not null, notes text, active boolean not null default true, created_at timestamptz default now());
create table if not exists public.partner_notices(id bigserial primary key, scope text not null default 'all' check (scope in ('all','kind','deal')), kind text, deal_id bigint references public.deals on delete cascade, title text not null, body text, created_at timestamptz default now());
alter table public.ref_clicks enable row level security;
alter table public.commissions enable row level security;
alter table public.payouts enable row level security;
alter table public.partner_assets enable row level security;
alter table public.partner_notices enable row level security;
drop policy if exists com_adm on public.commissions; create policy com_adm on public.commissions for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists pay_adm on public.payouts; create policy pay_adm on public.payouts for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists pas_adm on public.partner_assets; create policy pas_adm on public.partner_assets for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists pno_adm on public.partner_notices; create policy pno_adm on public.partner_notices for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists clk_adm on public.ref_clicks; create policy clk_adm on public.ref_clicks for select using (public.is_admin());
insert into public.settings(key,value) values ('payout_min_usd','20'),('commission_hold_days','14') on conflict (key) do nothing;

-- 3. Locked terms: agreement, fees and commission cannot change after the partner accepts (the link itself can be replaced)
create or replace function public.deals_guard() returns trigger language plpgsql as $$
begin
  if old.status<>'offered' and (new.agreement<>old.agreement or new.setup_usd<>old.setup_usd or new.monthly_usd<>old.monthly_usd or new.commission_pct<>old.commission_pct or new.commission_months<>old.commission_months) then
    raise exception 'This deal was already accepted. The agreement, fees and commission cannot be changed. Create a new deal instead.';
  end if;
  return new;
end $$;

-- 4. Request a deal (open to any kind of partner)
drop function if exists public.submit_deal_request(text,text,text,text,text,text);
create or replace function public.submit_deal_request(n text, c text, e text, p text, k text, d text, a text, l text) returns void language plpgsql security definer set search_path=public as $$
begin
  if length(trim(coalesce(n,'')))<2 or length(n)>120 then raise exception 'Please enter your name'; end if;
  if e is null or e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(e)>200 then raise exception 'Please enter a valid email'; end if;
  if length(trim(coalesce(d,'')))<10 or length(d)>3000 then raise exception 'Please describe what you are working on (at least a sentence)'; end if;
  if exists(select 1 from public.deal_requests where lower(email)=lower(e) and created_at>now()-interval '10 minutes') then raise exception 'You already sent a request. Please wait a few minutes.'; end if;
  if (select count(*) from public.deal_requests where created_at>now()-interval '1 hour')>=40 then raise exception 'Too many requests right now. Please try again later.'; end if;
  insert into public.deal_requests(name,company,email,phone,kind,details,audience,links)
  values(trim(n),left(trim(coalesce(c,'')),160),lower(trim(e)),left(trim(coalesce(p,'')),40),
    case when k in ('hotel','business','creator','affiliate','school','ngo','agency','event','developer','professional') then k else 'other' end,
    trim(d),left(trim(coalesce(a,'')),120),left(trim(coalesce(l,'')),600));
end $$;
grant execute on function public.submit_deal_request(text,text,text,text,text,text,text,text) to anon, authenticated;

-- 5. Link taps
create or replace function public.track_click(c text) returns void language plpgsql security definer set search_path=public as $$
begin
  if c is null or length(c)>40 then return; end if;
  if not exists(select 1 from public.profiles where ref_code=lower(c) and not ref_disabled) then return; end if;
  if (select count(*) from public.ref_clicks where code=lower(c) and at>now()-interval '1 minute')>=30 then return; end if;
  insert into public.ref_clicks(code) values(lower(c));
end $$;
grant execute on function public.track_click(text) to anon, authenticated;

-- 6. Partner opens a deal link (adds expiry, suspension, commission summary)
create or replace function public.get_deal(tok text) returns jsonb language plpgsql security definer set search_path=public as $$
declare d public.deals; uid uuid:=auth.uid(); mine boolean; rate numeric;
begin
  select * into d from public.deals where token=tok;
  if not found then return null; end if;
  if d.status='cancelled' then return jsonb_build_object('status','cancelled','name',d.name); end if;
  if d.status='offered' and d.offer_expires is not null and d.offer_expires<now() then return jsonb_build_object('status','expired','name',d.name); end if;
  mine:=uid is not null and d.accepted_by=uid;
  if d.accepted_by is not null and not mine then return jsonb_build_object('status','taken','name',d.name); end if;
  if mine and d.suspended then return jsonb_build_object('status','suspended','name',d.name); end if;
  rate:=coalesce((select (value#>>'{}')::numeric from public.settings where key='usd_ngn_rate'),1500);
  return jsonb_build_object('name',d.name,'kind',d.kind,'status',d.status,'setup_usd',d.setup_usd,'monthly_usd',d.monthly_usd,'commission_pct',d.commission_pct,'commission_months',d.commission_months,'agreement',d.agreement,'rate',rate,'mine',mine,'accepted_at',d.accepted_at,'signer',d.signer_name,'paid_until',d.paid_until,'offer_expires',d.offer_expires,
    'pending_payment',exists(select 1 from public.payment_requests where deal_id=d.id and status='pending'),
    'download_url',case when mine and d.status='active' and (d.paid_until is null or d.paid_until>now()) then d.download_url end);
end $$;
grant execute on function public.get_deal(text) to anon, authenticated;

-- 7. Accept: free deals (for example affiliates with commission only) activate straight away
create or replace function public.accept_deal(tok text, signer text) returns void language plpgsql security definer set search_path=public as $$
declare d public.deals; em text; free boolean;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if length(trim(coalesce(signer,'')))<3 then raise exception 'Type your full name to agree'; end if;
  select * into d from public.deals where token=tok and status='offered' and accepted_by is null;
  if not found then raise exception 'This deal is not available to accept'; end if;
  if d.offer_expires is not null and d.offer_expires<now() then raise exception 'This offer has expired. Ask the founder for a new link.'; end if;
  free:=(d.setup_usd+d.monthly_usd)=0;
  update public.deals set status=case when free then 'active' else 'accepted' end, accepted_by=auth.uid(), signer_name=trim(signer), accepted_at=now() where id=d.id;
  if free then update public.profiles set access_status='active', plan='free', tier=d.tier, access_until=null where id=auth.uid() and access_status<>'suspended'; end if;
  select email into em from public.profiles where id=auth.uid();
  insert into public.audit_log(actor,target,action,detail) values(em,tok,'deal_accepted',jsonb_build_object('signer',trim(signer),'free',free));
end $$;

-- 8. Partner dashboard data
create or replace function public.partner_dashboard(tok text) returns jsonb language plpgsql security definer set search_path=public as $$
declare d public.deals; pr public.profiles; minp numeric;
begin
  select * into d from public.deals where token=tok and accepted_by=auth.uid() and status='active';
  if not found then raise exception 'Deal not available'; end if;
  if d.suspended then return jsonb_build_object('suspended',true); end if;
  select * into pr from public.profiles where id=d.accepted_by;
  minp:=coalesce((select (value#>>'{}')::numeric from public.settings where key='payout_min_usd'),20);
  return jsonb_build_object(
   'ref_code',pr.ref_code,'ref_disabled',pr.ref_disabled,'min_payout',minp,
   'clicks',(select count(*) from public.ref_clicks where code=pr.ref_code),
   'signups',(select count(*) from public.profiles q where q.referred_by=pr.ref_code),
   'paying',(select count(*) from public.profiles q where q.referred_by=pr.ref_code and q.access_status='active' and q.plan='standard' and (q.access_until is null or q.access_until>now())),
   'referrals',(select coalesce(jsonb_agg(z),'[]'::jsonb) from (select split_part(coalesce(nullif(q.full_name,''),'Someone'),' ',1) as name, q.created_at as joined,
       case when q.access_status='active' and q.plan='standard' and (q.access_until is null or q.access_until>now()) then 'paying' when q.access_status='active' and (q.access_until is null or q.access_until>now()) then 'free access' else 'signed up' end as status
       from public.profiles q where q.referred_by=pr.ref_code order by q.created_at desc limit 200) z),
   'pending',coalesce((select sum(amount_usd) from public.commissions where deal_id=d.id and status='accrued' and available_at>now()),0),
   'available',coalesce((select sum(amount_usd) from public.commissions where deal_id=d.id and status='accrued' and available_at<=now()),0),
   'requested',coalesce((select sum(amount_usd) from public.commissions where deal_id=d.id and status='requested'),0),
   'paid',coalesce((select sum(amount_usd) from public.commissions where deal_id=d.id and status='paid'),0),
   'assets',(select coalesce(jsonb_agg(z),'[]'::jsonb) from (select a.title,a.version,a.url,a.notes from public.partner_assets a where a.active and (a.scope='all' or (a.scope='kind' and a.kind=d.kind)) order by a.id desc limit 20) z),
   'notices',(select coalesce(jsonb_agg(z),'[]'::jsonb) from (select n.title,n.body,n.created_at from public.partner_notices n where n.scope='all' or (n.scope='kind' and n.kind=d.kind) or (n.scope='deal' and n.deal_id=d.id) order by n.id desc limit 10) z),
   'payments',(select coalesce(jsonb_agg(z),'[]'::jsonb) from (select p.created_at as date,p.amount,p.currency,p.reference from public.payment_requests p where p.deal_id=d.id and p.status='approved' order by p.id desc limit 50) z));
end $$;

create or replace function public.request_payout(tok text) returns void language plpgsql security definer set search_path=public as $$
declare d public.deals; amt numeric; minp numeric; pid bigint;
begin
  select * into d from public.deals where token=tok and accepted_by=auth.uid() and status='active' and not suspended;
  if not found then raise exception 'Deal not available'; end if;
  minp:=coalesce((select (value#>>'{}')::numeric from public.settings where key='payout_min_usd'),20);
  select coalesce(sum(amount_usd),0) into amt from public.commissions where deal_id=d.id and status='accrued' and available_at<=now();
  if amt<=0 or amt<minp then raise exception 'The minimum payout is $%', minp; end if;
  insert into public.payouts(deal_id,amount_usd) values(d.id,amt) returning id into pid;
  update public.commissions set status='requested', payout_id=pid where deal_id=d.id and status='accrued' and available_at<=now();
end $$;

-- 9. Owner: approve payments (adds commission for referred customers), partner stats and actions
create or replace function public.admin_decide_payment(pid bigint, approve boolean, days int) returns void language plpgsql security definer set search_path=public as $$
declare r public.payment_requests; d public.deals; pd public.deals; refcode text; joined timestamptz;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into r from public.payment_requests where id=pid and status='pending';
  if not found then raise exception 'Already handled'; end if;
  update public.payment_requests set status=case when approve then 'approved' else 'rejected' end, handled_at=now() where id=pid;
  if approve then
    if r.deal_id is not null then
      update public.deals set status='active', paid_until=greatest(coalesce(paid_until,now()),now())+make_interval(days=>days) where id=r.deal_id returning * into d;
      update public.profiles set access_status='active', plan='standard', tier=d.tier, access_until=d.paid_until where id=coalesce(d.accepted_by,r.user_id);
    else
      update public.profiles set access_status='active', plan='standard', access_until=greatest(coalesce(access_until,now()),now())+make_interval(days=>days) where id=r.user_id;
      select referred_by, created_at into refcode, joined from public.profiles where id=r.user_id;
      if refcode is not null then
        select dl.* into pd from public.deals dl join public.profiles pr on pr.id=dl.accepted_by
          where pr.ref_code=refcode and dl.status='active' and not dl.suspended and dl.commission_pct>0 and not pr.ref_disabled
            and joined>now()-make_interval(months=>dl.commission_months) limit 1;
        if found then
          insert into public.commissions(deal_id,referred_user,payment_id,amount_usd,available_at)
          values(pd.id,r.user_id,r.id,round(coalesce(r.usd_value,r.amount)*pd.commission_pct/100,2),now()+make_interval(days=>coalesce((select (value#>>'{}')::int from public.settings where key='commission_hold_days'),14)))
          on conflict (payment_id) do nothing;
        end if;
      end if;
    end if;
  end if;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),(select email from public.profiles where id=r.user_id),case when approve then 'payment_approved' else 'payment_rejected' end,jsonb_build_object('amount',r.amount,'currency',r.currency,'days',days,'reference',r.reference,'deal_id',r.deal_id));
end $$;

create or replace function public.admin_partner_stats() returns jsonb language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  return (select coalesce(jsonb_agg(x order by x.id desc),'[]'::jsonb) from (
    select d.id, d.name, d.kind, d.status, d.suspended, pr.ref_code, pr.email,
      (select count(*) from public.ref_clicks c where c.code=pr.ref_code) as clicks,
      (select count(*) from public.profiles q where q.referred_by=pr.ref_code) as signups,
      (select count(*) from public.profiles q where q.referred_by=pr.ref_code and q.access_status='active' and q.plan='standard' and (q.access_until is null or q.access_until>now())) as paying,
      coalesce((select sum(m.amount_usd) from public.commissions m where m.deal_id=d.id and m.status='accrued' and m.available_at>now()),0) as pending,
      coalesce((select sum(m.amount_usd) from public.commissions m where m.deal_id=d.id and m.status='accrued' and m.available_at<=now()),0) as available,
      coalesce((select sum(m.amount_usd) from public.commissions m where m.deal_id=d.id and m.status='requested'),0) as requested,
      coalesce((select sum(m.amount_usd) from public.commissions m where m.deal_id=d.id and m.status='paid'),0) as paid
    from public.deals d left join public.profiles pr on pr.id=d.accepted_by where d.status in ('accepted','active')) x);
end $$;

create or replace function public.admin_partner_action(did bigint, act text) returns void language plpgsql security definer set search_path=public as $$
declare d public.deals;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into d from public.deals where id=did;
  if not found then raise exception 'Deal not found'; end if;
  if act='suspend' then
    update public.deals set suspended=true where id=did;
    if d.accepted_by is not null then update public.profiles set ref_disabled=true, access_status=case when access_status='suspended' then 'suspended' else 'inactive' end where id=d.accepted_by; end if;
  elsif act='restore' then
    update public.deals set suspended=false where id=did;
    if d.accepted_by is not null then update public.profiles set ref_disabled=false, access_status=case when d.status='active' and (d.paid_until is null or d.paid_until>now()) then 'active' else 'inactive' end, access_until=d.paid_until where id=d.accepted_by and access_status<>'suspended'; end if;
  elsif act='remove' then
    update public.deals set suspended=true, status='cancelled' where id=did;
    if d.accepted_by is not null then update public.profiles set ref_disabled=true, access_status=case when access_status='suspended' then 'suspended' else 'inactive' end where id=d.accepted_by; end if;
  else raise exception 'Unknown action'; end if;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),d.name,'partner_'||act,jsonb_build_object('deal_id',did));
end $$;

create or replace function public.admin_group_action(k text, act text) returns void language plpgsql security definer set search_path=public as $$
declare r record;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if act not in ('suspend','restore') then raise exception 'Unknown action'; end if;
  for r in select id from public.deals where (k='all' or kind=k) and status in ('accepted','active') loop
    perform public.admin_partner_action(r.id,act);
  end loop;
end $$;

create or replace function public.admin_payout_decision(pid bigint, ok boolean, ref text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if ok then
    update public.payouts set status='paid', paid_at=now(), reference=ref where id=pid and status='requested';
    if not found then raise exception 'Already handled'; end if;
    update public.commissions set status='paid' where payout_id=pid;
  else
    update public.payouts set status='rejected' where id=pid and status='requested';
    if not found then raise exception 'Already handled'; end if;
    update public.commissions set status='accrued', payout_id=null where payout_id=pid;
  end if;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),pid::text,case when ok then 'payout_paid' else 'payout_rejected' end,jsonb_build_object('reference',ref));
end $$;

create or replace function public.admin_regen_token(did bigint) returns text language plpgsql security definer set search_path=public as $$
declare t text:=replace(gen_random_uuid()::text,'-','')||substr(replace(gen_random_uuid()::text,'-',''),1,8);
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  update public.deals set token=t where id=did;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),did::text,'deal_link_replaced','{}'::jsonb);
  return t;
end $$;
