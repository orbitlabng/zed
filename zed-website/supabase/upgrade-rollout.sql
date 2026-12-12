-- ZED upgrade: release channels, per-user download tracking, Download / Update label.
-- Run once in Supabase > SQL Editor, after setup.sql and upgrade-tiers-v12.sql.

-- 1. Each release belongs to one channel (the plan it is shipped to).
alter table public.releases add column if not exists channel text not null default 'general'
  check (channel in ('general','pro','pro_max'));

-- 2. Remember the last version each user downloaded, per channel.
create table if not exists public.user_downloads(
  user_id uuid not null references public.profiles on delete cascade,
  channel text not null,
  version text not null,
  downloaded_at timestamptz default now(),
  primary key (user_id, channel));
alter table public.user_downloads enable row level security;
drop policy if exists ud_sel on public.user_downloads;
create policy ud_sel on public.user_downloads for select using (user_id=auth.uid() or public.is_admin());
-- No insert/update policy: writes only happen through record_download() below.

-- 3. The release this customer should see, and whether they need Download or Update.
--    state: 'download' = never downloaded this channel, 'update' = downloaded an older version,
--           'current' = already have this version.
create or replace function public.my_release()
returns table(rel_id bigint, rel_version text, rel_url text, rel_notes text, state text)
language plpgsql stable security definer set search_path=public as $$
declare ch text; r public.releases%rowtype; dv text;
begin
  if auth.uid() is null then return; end if;
  if not (public.is_admin() or exists(select 1 from public.profiles p where p.id=auth.uid() and p.access_status='active')) then return; end if;
  select coalesce(p.tier,'general') into ch from public.profiles p where p.id=auth.uid();
  select * into r from public.releases x where x.active and x.channel=ch order by x.id desc limit 1;
  if not found then return; end if;
  select d.version into dv from public.user_downloads d where d.user_id=auth.uid() and d.channel=ch;
  return query select r.id, r.version, r.url, r.notes,
    case when dv is null then 'download' when dv=r.version then 'current' else 'update' end;
end $$;
grant execute on function public.my_release() to authenticated;

-- 4. Called when the customer clicks Download or Update. Records the version and returns the link.
create or replace function public.record_download(p_release bigint) returns text
language plpgsql security definer set search_path=public as $$
declare ch text; r public.releases%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if not (public.is_admin() or exists(select 1 from public.profiles p where p.id=auth.uid() and p.access_status='active')) then
    raise exception 'Downloads unlock when your access is active';
  end if;
  select coalesce(p.tier,'general') into ch from public.profiles p where p.id=auth.uid();
  select * into r from public.releases x where x.id=p_release;
  if not found or not r.active or r.channel<>ch then raise exception 'This release is not available for your plan'; end if;
  insert into public.user_downloads(user_id,channel,version,downloaded_at) values(auth.uid(),ch,r.version,now())
    on conflict (user_id,channel) do update set version=excluded.version, downloaded_at=excluded.downloaded_at;
  return r.url;
end $$;
grant execute on function public.record_download(bigint) to authenticated;
