-- ZED upgrade 3: Deals (partner requests, private deal links, agreement, payment, custom build download).
-- Run ONCE in Supabase > SQL Editor, after the AI-credits and payments SQL files.
create table if not exists public.deals(
  id bigserial primary key,
  token text unique not null default (replace(gen_random_uuid()::text,'-','')||substr(replace(gen_random_uuid()::text,'-',''),1,8)),
  name text not null, contact_email text,
  kind text not null default 'business' check (kind in ('hotel','business','creator','professional','other')),
  setup_usd numeric not null default 0 check (setup_usd>=0), monthly_usd numeric not null default 0 check (monthly_usd>=0),
  tier text not null default 'pro' check (tier in ('basic','pro','plus','pro_plus')),
  agreement text not null default '', download_url text, notes text,
  status text not null default 'offered' check (status in ('offered','accepted','active','cancelled')),
  accepted_by uuid references public.profiles on delete set null, signer_name text, accepted_at timestamptz,
  paid_until timestamptz, created_at timestamptz default now());
create table if not exists public.deal_requests(
  id bigserial primary key, name text, company text, email text, phone text, kind text, details text,
  handled boolean not null default false, created_at timestamptz default now());
alter table public.payment_requests add column if not exists deal_id bigint references public.deals on delete set null;
alter table public.deals enable row level security;
alter table public.deal_requests enable row level security;
create policy deals_adm on public.deals for all using (public.is_admin()) with check (public.is_admin());
create policy dreq_adm on public.deal_requests for all using (public.is_admin()) with check (public.is_admin());

-- Once a partner has accepted, the agreement and fees can no longer be changed.
create or replace function public.deals_guard() returns trigger language plpgsql as $$
begin
  if old.status<>'offered' and (new.agreement<>old.agreement or new.setup_usd<>old.setup_usd or new.monthly_usd<>old.monthly_usd or new.token<>old.token) then
    raise exception 'This deal was already accepted. The agreement and fees cannot be changed. Create a new deal instead.';
  end if;
  return new;
end $$;
drop trigger if exists deals_guard on public.deals;
create trigger deals_guard before update on public.deals for each row execute function public.deals_guard();

-- Public: request a deal
create or replace function public.submit_deal_request(n text, c text, e text, p text, k text, d text) returns void language plpgsql security definer set search_path=public as $$
begin
  if length(trim(coalesce(n,'')))<2 or length(n)>120 then raise exception 'Please enter your name'; end if;
  if e is null or e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(e)>200 then raise exception 'Please enter a valid email'; end if;
  if length(trim(coalesce(d,'')))<10 or length(d)>3000 then raise exception 'Please describe what you need (at least a sentence)'; end if;
  if exists(select 1 from public.deal_requests where lower(email)=lower(e) and created_at>now()-interval '10 minutes') then raise exception 'You already sent a request. Please wait a few minutes.'; end if;
  if (select count(*) from public.deal_requests where created_at>now()-interval '1 hour')>=40 then raise exception 'Too many requests right now. Please try again later.'; end if;
  insert into public.deal_requests(name,company,email,phone,kind,details) values(trim(n),left(trim(coalesce(c,'')),160),lower(trim(e)),left(trim(coalesce(p,'')),40),case when k in ('hotel','business','creator','professional') then k else 'other' end,trim(d));
end $$;
grant execute on function public.submit_deal_request(text,text,text,text,text,text) to anon, authenticated;

-- Partner: open a private deal link
create or replace function public.get_deal(tok text) returns jsonb language plpgsql security definer set search_path=public as $$
declare d public.deals; uid uuid:=auth.uid(); mine boolean; rate numeric;
begin
  select * into d from public.deals where token=tok;
  if not found then return null; end if;
  if d.status='cancelled' then return jsonb_build_object('status','cancelled','name',d.name); end if;
  mine:=uid is not null and d.accepted_by=uid;
  if d.accepted_by is not null and not mine then return jsonb_build_object('status','taken','name',d.name); end if;
  rate:=coalesce((select (value#>>'{}')::numeric from public.settings where key='usd_ngn_rate'),1500);
  return jsonb_build_object('name',d.name,'kind',d.kind,'status',d.status,'setup_usd',d.setup_usd,'monthly_usd',d.monthly_usd,'agreement',d.agreement,'rate',rate,'mine',mine,'accepted_at',d.accepted_at,'signer',d.signer_name,'paid_until',d.paid_until,
    'pending_payment',exists(select 1 from public.payment_requests where deal_id=d.id and status='pending'),
    'download_url',case when mine and d.status='active' and d.paid_until>now() then d.download_url end);
end $$;
grant execute on function public.get_deal(text) to anon, authenticated;

create or replace function public.accept_deal(tok text, signer text) returns void language plpgsql security definer set search_path=public as $$
declare em text;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if length(trim(coalesce(signer,'')))<3 then raise exception 'Type your full name to agree'; end if;
  update public.deals set status='accepted', accepted_by=auth.uid(), signer_name=trim(signer), accepted_at=now() where token=tok and status='offered' and accepted_by is null;
  if not found then raise exception 'This deal is not available to accept'; end if;
  select email into em from public.profiles where id=auth.uid();
  insert into public.audit_log(actor,target,action,detail) values(em,tok,'deal_accepted',jsonb_build_object('signer',trim(signer)));
end $$;

create or replace function public.deal_payment_info(tok text) returns jsonb language plpgsql security definer set search_path=public as $$
declare d public.deals; rate numeric; due numeric;
begin
  select * into d from public.deals where token=tok and accepted_by=auth.uid() and status in ('accepted','active');
  if not found then raise exception 'Deal not available'; end if;
  rate:=coalesce((select (value#>>'{}')::numeric from public.settings where key='usd_ngn_rate'),1500);
  due:=case when d.status='accepted' then d.setup_usd+d.monthly_usd else d.monthly_usd end;
  return jsonb_build_object('usd',due,'ngn',round(due*rate),'bank',(select value#>>'{}' from public.settings where key='bank_details'),'wallet',(select value#>>'{}' from public.settings where key='crypto_wallet'));
end $$;

create or replace function public.submit_deal_payment(tok text, amt numeric, cur text, mth text, ref text, proof text) returns void language plpgsql security definer set search_path=public as $$
declare d public.deals; rate numeric;
begin
  select * into d from public.deals where token=tok and accepted_by=auth.uid() and status in ('accepted','active');
  if not found then raise exception 'Deal not available'; end if;
  if cur not in ('USD','NGN') then raise exception 'Choose Naira or Dollars'; end if;
  if amt is null or amt<=0 then raise exception 'Enter the amount you paid'; end if;
  if proof is null or proof not like auth.uid()::text||'/%' then raise exception 'Upload your payment screenshot first'; end if;
  if length(trim(coalesce(ref,'')))<4 then raise exception 'Enter your payment reference'; end if;
  rate:=coalesce((select (value#>>'{}')::numeric from public.settings where key='usd_ngn_rate'),1500);
  insert into public.payment_requests(user_id,amount,currency,method,reference,proof_path,usd_value,deal_id)
    values(auth.uid(),amt,cur,mth,trim(ref),proof,case when cur='USD' then amt else round(amt/rate,2) end,d.id);
end $$;

-- Owner approves a payment: normal customers as before; deal payments activate the deal and the partner's account.
create or replace function public.admin_decide_payment(pid bigint, approve boolean, days int) returns void language plpgsql security definer set search_path=public as $$
declare r public.payment_requests; d public.deals;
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
    end if;
  end if;
  insert into public.audit_log(actor,target,action,detail) values((select email from auth.users where id=auth.uid()),(select email from public.profiles where id=r.user_id),case when approve then 'payment_approved' else 'payment_rejected' end,jsonb_build_object('amount',r.amount,'currency',r.currency,'days',days,'reference',r.reference,'deal_id',r.deal_id));
end $$;
