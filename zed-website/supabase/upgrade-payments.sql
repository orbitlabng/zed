-- ZED upgrade 2: payment details, screenshot proof, NGN + USD prices, optional auto-activation.
-- Run ONCE in Supabase > SQL Editor (after the earlier SQL files).
alter table public.payment_requests add column if not exists currency text not null default 'USD' check (currency in ('USD','NGN'));
alter table public.payment_requests add column if not exists proof_path text;
alter table public.payment_requests add column if not exists auto boolean not null default false;
alter table public.payment_requests add column if not exists usd_value numeric;
drop policy if exists pay_ins on public.payment_requests;   -- customers now pay only through submit_payment()

insert into public.settings(key,value) values
 ('bank_details','""'),('crypto_wallet','""'),('usd_ngn_rate','1500'),('auto_activate','false'),('auto_days','30')
on conflict (key) do nothing;

-- Private bucket for payment screenshots (owner can view all, customers only their own)
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('proofs','proofs',false,5242880,array['image/png','image/jpeg','image/webp'])
on conflict (id) do nothing;
drop policy if exists proofs_ins on storage.objects;
drop policy if exists proofs_sel on storage.objects;
create policy proofs_ins on storage.objects for insert to authenticated with check (bucket_id='proofs' and (storage.foldername(name))[1]=auth.uid()::text);
create policy proofs_sel on storage.objects for select to authenticated using (bucket_id='proofs' and ((storage.foldername(name))[1]=auth.uid()::text or public.is_admin()));

create or replace function public.payment_info() returns jsonb language plpgsql security definer set search_path=public as $$
declare usd numeric; rate numeric;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  usd:=coalesce((select price_override from public.profiles where id=auth.uid()),(select (value#>>'{}')::numeric from public.settings where key='standard_price'),10);
  rate:=coalesce((select (value#>>'{}')::numeric from public.settings where key='usd_ngn_rate'),1500);
  return jsonb_build_object('usd',usd,'ngn',round(usd*rate),'bank',(select value#>>'{}' from public.settings where key='bank_details'),'wallet',(select value#>>'{}' from public.settings where key='crypto_wallet'));
end $$;

create or replace function public.submit_payment(amt numeric, cur text, mth text, ref text, proof text) returns jsonb language plpgsql security definer set search_path=public as $$
declare p public.profiles; usd numeric; rate numeric; exp numeric; pid bigint; days int; done boolean:=false; em text;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if cur not in ('USD','NGN') then raise exception 'Choose Naira or Dollars'; end if;
  if amt is null or amt<=0 then raise exception 'Enter the amount you paid'; end if;
  if proof is null or proof not like auth.uid()::text||'/%' then raise exception 'Upload your payment screenshot first'; end if;
  if length(trim(coalesce(ref,'')))<4 then raise exception 'Enter your payment reference'; end if;
  select * into p from public.profiles where id=auth.uid();
  usd:=coalesce(p.price_override,(select (value#>>'{}')::numeric from public.settings where key='standard_price'),10);
  rate:=coalesce((select (value#>>'{}')::numeric from public.settings where key='usd_ngn_rate'),1500);
  exp:=case when cur='USD' then usd else round(usd*rate) end;
  insert into public.payment_requests(user_id,amount,currency,method,reference,proof_path,usd_value)
    values(auth.uid(),amt,cur,mth,trim(ref),proof,case when cur='USD' then amt else round(amt/rate,2) end) returning id into pid;
  if (select value from public.settings where key='auto_activate')='true'::jsonb
     and p.access_status<>'suspended' and amt=exp
     and not (p.access_status='active' and (p.access_until is null or p.access_until>now()+interval '3 days'))
     and not exists(select 1 from public.payment_requests where lower(reference)=lower(trim(ref)) and id<>pid) then
    days:=coalesce((select (value#>>'{}')::int from public.settings where key='auto_days'),30);
    update public.payment_requests set status='approved', handled_at=now(), auto=true where id=pid;
    update public.profiles set access_status='active', plan='standard', access_until=greatest(coalesce(access_until,now()),now())+make_interval(days=>days) where id=auth.uid();
    select email into em from public.profiles where id=auth.uid();
    insert into public.audit_log(actor,target,action,detail) values('system (auto)',em,'payment_auto_approved',jsonb_build_object('amount',amt,'currency',cur,'days',days,'reference',trim(ref)));
    done:=true;
  end if;
  return jsonb_build_object('auto_activated',done,'expected',exp);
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
   'revenue',coalesce((select round(sum(coalesce(usd_value,amount)),2) from public.payment_requests where status='approved' and not auto),0),
   'auto_revenue',coalesce((select round(sum(coalesce(usd_value,amount)),2) from public.payment_requests where status='approved' and auto),0)) from public.profiles);
end $$;

create or replace function public.public_settings() returns jsonb language sql stable security definer set search_path=public as $$
 select jsonb_build_object(
  'price',(select value from settings where key='standard_price'),
  'usd_ngn_rate',(select value from settings where key='usd_ngn_rate'),
  'founder_email',(select value from settings where key='founder_email'),
  'download_url',(select value from settings where key='download_url'),
  'enforcement',(select value from settings where key='enforcement'),
  'maintenance',(select value from settings where key='maintenance'),
  'restricted_note',(select value from settings where key='restricted_note'),
  'latest',(select to_jsonb(r)-'id' from releases r where r.active order by r.id desc limit 1)) $$;
grant execute on function public.public_settings() to anon, authenticated;
