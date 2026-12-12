-- ZED fix: Basic (free) users can always use the shared Gemini keys; paid tiers apply only while access is active.
-- Run ONCE in Supabase > SQL Editor.
create or replace function public.ai_gate(uid uuid, cost int) returns jsonb language plpgsql security definer set search_path=public as $$
declare p public.profiles; etier text; lim int; u int; own text; d date:=(now() at time zone 'Africa/Lagos')::date; adm boolean;
begin
  select * into p from public.profiles where id=uid;
  if not found then raise exception 'No account'; end if;
  adm:=exists(select 1 from public.admins where user_id=uid);
  if p.access_status='suspended' then raise exception 'Your account is suspended'; end if;
  if not adm and (select value from public.settings where key='maintenance')='true'::jsonb then raise exception 'ZED is under maintenance'; end if;
  etier:=case when p.tier<>'basic' and p.access_status='active' and (p.access_until is null or p.access_until>now()) then p.tier else 'basic' end;
  if etier<>'basic' then
    select key into own from public.user_keys where user_id=uid;
    if own is not null then return jsonb_build_object('pool','own','key',own,'remaining',null); end if;
  end if;
  lim:=coalesce((select (value->>etier)::int from public.settings where key='tier_limits'),100);
  insert into public.usage_daily(user_id,day,used) values(uid,d,0) on conflict do nothing;
  update public.usage_daily set used=used+cost where user_id=uid and day=d and used+cost<=lim returning used into u;
  if u is null then raise exception 'Your daily credits are finished. They reset at midnight (Lagos time). Upgrade your plan for more.'; end if;
  return jsonb_build_object('pool',case when etier='basic' then 'basic' else 'pro' end,'remaining',lim-u);
end $$;

create or replace function public.my_ai_status() returns jsonb language plpgsql security definer set search_path=public as $$
declare p public.profiles; etier text; lim int; u int;
begin
  select * into p from public.profiles where id=auth.uid();
  if not found then return '{}'::jsonb; end if;
  etier:=case when p.tier<>'basic' and p.access_status='active' and (p.access_until is null or p.access_until>now()) then p.tier else 'basic' end;
  lim:=coalesce((select (value->>etier)::int from public.settings where key='tier_limits'),100);
  select used into u from public.usage_daily where user_id=auth.uid() and day=(now() at time zone 'Africa/Lagos')::date;
  u:=coalesce(u,0);
  return jsonb_build_object('tier',etier,'limit',lim,'used',u,'remaining',greatest(lim-u,0),'own_key',etier<>'basic' and exists(select 1 from public.user_keys where user_id=auth.uid()));
end $$;

-- Current model names (Google retired or restricted the 2.5 models for new projects). Edit later in Admin > Settings.
insert into public.settings(key,value) values('ai_models','{"gemini-3.8-flash":1,"gemini-3.6-flash":1,"gemini-3.5-flash-lite":1}')
on conflict (key) do update set value=excluded.value;
