create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'Community member' check (char_length(display_name) between 1 and 80),
  avatar_url text,
  phone text,
  circle_her_opt_in boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.communities (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 2 and 100),
  community_type text not null default 'private' check (community_type in ('college','workplace','residential','neighbourhood','club','private')),
  description text,
  join_mode text not null default 'approval' check (join_mode in ('open','approval','invite')),
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now()
);

create unique index if not exists communities_name_lower_idx on public.communities (lower(name));

create table if not exists public.community_members (
  community_id uuid not null references public.communities(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('member','admin')),
  status text not null default 'pending' check (status in ('pending','active','rejected','left')),
  created_at timestamptz not null default now(),
  primary key (community_id, user_id)
);

create table if not exists public.rides (
  id uuid primary key default gen_random_uuid(),
  community_id uuid not null references public.communities(id),
  created_by uuid not null references public.profiles(id),
  title text not null check (char_length(title) between 3 and 120),
  from_location text not null check (char_length(from_location) between 2 and 160),
  to_location text not null check (char_length(to_location) between 2 and 160),
  departure_at timestamptz not null,
  seats_total integer not null check (seats_total between 1 and 12),
  seats_taken integer not null default 0 check (seats_taken >= 0 and seats_taken <= seats_total),
  price_per_person numeric(10,2) check (price_per_person is null or price_per_person >= 0),
  note text check (note is null or char_length(note) <= 500),
  women_only boolean not null default false,
  approval_required boolean not null default true,
  status text not null default 'open' check (status in ('open','cancelled','completed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists rides_community_departure_idx on public.rides (community_id, departure_at) where status = 'open';

create table if not exists public.group_orders (
  id uuid primary key default gen_random_uuid(),
  community_id uuid not null references public.communities(id),
  created_by uuid not null references public.profiles(id),
  title text not null check (char_length(title) between 3 and 120),
  order_type text not null check (order_type in ('food','grocery')),
  store_name text not null check (char_length(store_name) between 2 and 120),
  delivery_location text not null check (char_length(delivery_location) between 2 and 160),
  details text check (details is null or char_length(details) <= 1000),
  deadline timestamptz not null,
  participant_limit integer not null check (participant_limit between 2 and 30),
  participants_count integer not null default 1 check (participants_count >= 1 and participants_count <= participant_limit),
  estimated_total numeric(10,2) check (estimated_total is null or estimated_total >= 0),
  women_only boolean not null default false,
  approval_required boolean not null default true,
  status text not null default 'open' check (status in ('open','cancelled','completed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists group_orders_community_deadline_idx on public.group_orders (community_id, deadline) where status = 'open';

create table if not exists public.ride_participants (
  id uuid primary key default gen_random_uuid(),
  ride_id uuid not null references public.rides(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  status text not null check (status in ('pending','approved','rejected','withdrawn','cancelled','completed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (ride_id, user_id)
);

create table if not exists public.order_participants (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.group_orders(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  status text not null check (status in ('pending','approved','rejected','withdrawn','cancelled','completed')),
  preferences text check (preferences is null or char_length(preferences) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (order_id, user_id)
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null,
  body text not null,
  created_at timestamptz not null default now(),
  read_at timestamptz
);

create index if not exists notifications_user_created_idx on public.notifications (user_id, created_at desc);

create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id),
  target_type text not null check (target_type in ('ride','group_order','user','community')),
  target_id uuid not null,
  reason text not null check (char_length(reason) between 3 and 300),
  details text check (details is null or char_length(details) <= 2000),
  status text not null default 'open' check (status in ('open','reviewing','resolved','dismissed')),
  created_at timestamptz not null default now()
);

create table if not exists public.platform_admins (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.blocks (
  blocker_id uuid not null references public.profiles(id) on delete cascade,
  blocked_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.profiles (id, display_name, avatar_url)
  values (
    new.id,
    coalesce(nullif(new.raw_user_meta_data->>'full_name', ''), nullif(new.raw_user_meta_data->>'name', ''), split_part(new.email, '@', 1), 'Community member'),
    new.raw_user_meta_data->>'avatar_url'
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

create or replace function public.is_active_member(p_community_id uuid)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.community_members
    where community_id = p_community_id and user_id = auth.uid() and status = 'active'
  );
$$;

create or replace function public.is_community_admin(p_community_id uuid)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.community_members
    where community_id = p_community_id and user_id = auth.uid() and status = 'active' and role = 'admin'
  );
$$;

create or replace function public.circle_her_enabled()
returns boolean language sql stable security definer set search_path = public
as $$
  select coalesce((select circle_her_opt_in from public.profiles where id = auth.uid()), false);
$$;

create or replace function public.have_shared_community(p_other_user_id uuid)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.community_members mine
    join public.community_members theirs using (community_id)
    where mine.user_id = auth.uid() and theirs.user_id = p_other_user_id
      and mine.status = 'active' and theirs.status = 'active'
  );
$$;

create or replace function public.is_platform_admin()
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.platform_admins where user_id=auth.uid());
$$;

create or replace function public.create_community(p_name text, p_description text default null, p_community_type text default 'private')
returns uuid language plpgsql security definer set search_path = public
as $$
declare community_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  insert into public.communities (name, description, community_type, join_mode, created_by)
  values (trim(p_name), nullif(trim(p_description), ''), p_community_type, 'approval', auth.uid())
  returning id into community_id;
  insert into public.community_members (community_id, user_id, role, status)
  values (community_id, auth.uid(), 'admin', 'active');
  return community_id;
end;
$$;

create or replace function public.join_community(p_community_id uuid)
returns text language plpgsql security definer set search_path = public
as $$
declare access_mode text; resulting_status text; admin_user uuid;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  select join_mode into access_mode from public.communities where id = p_community_id;
  if access_mode is null then raise exception 'Community not found'; end if;
  if access_mode = 'invite' then raise exception 'This community is invite-only'; end if;
  resulting_status := case when access_mode = 'open' then 'active' else 'pending' end;
  insert into public.community_members (community_id, user_id, status)
  values (p_community_id, auth.uid(), resulting_status)
  on conflict (community_id, user_id) do update set status = excluded.status;
  if resulting_status = 'pending' then
    for admin_user in select user_id from public.community_members
  where community_id = p_community_id and role = 'admin' and status = 'active'
    loop
  insert into public.notifications(user_id,title,body)
  values (admin_user,'Community membership request','A user requested to join '||(select name from public.communities where id=p_community_id)||'.');
    end loop;
  end if;
  return resulting_status;
end;
$$;

create or replace function public.list_community_requests(p_community_id uuid)
returns table (membership_id uuid, display_name text, requested_at timestamptz)
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_community_admin(p_community_id) then raise exception 'Not authorized'; end if;
  return query
    select cm.user_id, p.display_name, cm.created_at
    from public.community_members cm join public.profiles p on p.id=cm.user_id
    where cm.community_id=p_community_id and cm.status='pending'
    order by cm.created_at;
end;
$$;

create or replace function public.manage_community_request(p_community_id uuid, p_user_id uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = public
as $$
declare community_name text;
begin
  if not public.is_community_admin(p_community_id) then raise exception 'Not authorized'; end if;
  update public.community_members set status=case when p_approve then 'active' else 'rejected' end
  where community_id=p_community_id and user_id=p_user_id and status='pending';
  if not found then raise exception 'Request not found or already handled'; end if;
  select name into community_name from public.communities where id=p_community_id;
  insert into public.notifications(user_id,title,body)
  values (p_user_id,case when p_approve then 'Community request approved' else 'Community request declined' end,
    case when p_approve then 'You can now access '||community_name||'.' else 'Your request to join '||community_name||' was declined.' end);
end;
$$;

create or replace function public.join_listing(p_listing_type text, p_listing_id uuid, p_preferences text default null)
returns text language plpgsql security definer set search_path = public
as $$
declare item record; new_status text;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_listing_type = 'ride' then
    select * into item from public.rides where id = p_listing_id for update;
    if not found or item.status <> 'open' then raise exception 'Ride is not available'; end if;
    if item.departure_at <= now() then raise exception 'Ride departure has passed'; end if;
    if item.created_by = auth.uid() then raise exception 'You cannot join your own ride'; end if;
    if not public.is_active_member(item.community_id) then raise exception 'Join this community first'; end if;
    if item.women_only and not public.circle_her_enabled() then raise exception 'This listing is restricted to opted-in Circle Her members'; end if;
    if exists (select 1 from public.blocks where (blocker_id = auth.uid() and blocked_id = item.created_by) or (blocker_id = item.created_by and blocked_id = auth.uid())) then raise exception 'Participation is unavailable'; end if;
    if item.seats_taken >= item.seats_total then raise exception 'Ride is full'; end if;
    new_status := case when item.approval_required then 'pending' else 'approved' end;
    insert into public.ride_participants (ride_id,user_id,status) values (p_listing_id,auth.uid(),new_status)
    on conflict (ride_id,user_id) do update set status = excluded.status, updated_at = now()
      where public.ride_participants.status in ('withdrawn','rejected','cancelled');
    if not found then raise exception 'You already have a request for this ride'; end if;
    update public.rides set seats_taken = seats_taken + 1 where id = p_listing_id;
  elsif p_listing_type = 'order' then
    select * into item from public.group_orders where id = p_listing_id for update;
    if not found or item.status <> 'open' then raise exception 'Order is not available'; end if;
    if item.deadline <= now() then raise exception 'Order deadline has passed'; end if;
    if item.created_by = auth.uid() then raise exception 'You cannot join your own order'; end if;
    if not public.is_active_member(item.community_id) then raise exception 'Join this community first'; end if;
    if item.women_only and not public.circle_her_enabled() then raise exception 'This listing is restricted to opted-in Circle Her members'; end if;
    if exists (select 1 from public.blocks where (blocker_id = auth.uid() and blocked_id = item.created_by) or (blocker_id = item.created_by and blocked_id = auth.uid())) then raise exception 'Participation is unavailable'; end if;
    if item.participants_count >= item.participant_limit then raise exception 'Order is full'; end if;
    new_status := case when item.approval_required then 'pending' else 'approved' end;
    insert into public.order_participants (order_id,user_id,status,preferences) values (p_listing_id,auth.uid(),new_status,left(p_preferences,500))
    on conflict (order_id,user_id) do update set status = excluded.status, preferences=excluded.preferences, updated_at = now()
      where public.order_participants.status in ('withdrawn','rejected','cancelled');
    if not found then raise exception 'You already have a request for this order'; end if;
    update public.group_orders set participants_count = participants_count + 1 where id = p_listing_id;
  else
    raise exception 'Invalid listing type';
  end if;
  return new_status;
end;
$$;

create or replace function public.leave_listing(p_listing_type text, p_participation_id uuid)
returns void language plpgsql security definer set search_path = public
as $$
declare item record; parent_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_listing_type = 'ride' then
    select ride_id into parent_id from public.ride_participants where id=p_participation_id and user_id=auth.uid();
    if parent_id is null then raise exception 'Participation not found'; end if;
    perform 1 from public.rides where id=parent_id for update;
    select * into item from public.ride_participants where id=p_participation_id and user_id=auth.uid() for update;
    if not found then raise exception 'Participation not found'; end if;
    if item.status in ('pending','approved') then
      update public.ride_participants set status = 'withdrawn', updated_at = now() where id = p_participation_id;
      update public.rides set seats_taken = greatest(0,seats_taken-1) where id = parent_id;
    end if;
  elsif p_listing_type = 'order' then
    select order_id into parent_id from public.order_participants where id=p_participation_id and user_id=auth.uid();
    if parent_id is null then raise exception 'Participation not found'; end if;
    perform 1 from public.group_orders where id=parent_id for update;
    select * into item from public.order_participants where id=p_participation_id and user_id=auth.uid() for update;
    if not found then raise exception 'Participation not found'; end if;
    if item.status in ('pending','approved') then
      update public.order_participants set status = 'withdrawn', updated_at = now() where id = p_participation_id;
      update public.group_orders set participants_count = greatest(1,participants_count-1) where id = parent_id;
    end if;
  else
    raise exception 'Invalid listing type';
  end if;
end;
$$;

create or replace function public.manage_participation(p_listing_type text, p_participation_id uuid, p_new_status text)
returns void language plpgsql security definer set search_path = public
as $$
declare item record; parent_id uuid; owner_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_new_status not in ('approved','rejected') then raise exception 'Invalid decision'; end if;
  if p_listing_type = 'ride' then
    select ride_id into parent_id from public.ride_participants where id=p_participation_id;
    if parent_id is null then raise exception 'Request not found'; end if;
    select created_by into owner_id from public.rides where id=parent_id for update;
    if owner_id <> auth.uid() then raise exception 'Not authorized'; end if;
    select * into item from public.ride_participants where id=p_participation_id for update;
    if item.status <> 'pending' then raise exception 'Request is no longer pending'; end if;
    update public.ride_participants set status = p_new_status, updated_at = now() where id = p_participation_id;
    if p_new_status = 'rejected' then update public.rides set seats_taken = greatest(0,seats_taken-1) where id = parent_id; end if;
  elsif p_listing_type = 'order' then
    select order_id into parent_id from public.order_participants where id=p_participation_id;
    if parent_id is null then raise exception 'Request not found'; end if;
    select created_by into owner_id from public.group_orders where id=parent_id for update;
    if owner_id <> auth.uid() then raise exception 'Not authorized'; end if;
    select * into item from public.order_participants where id=p_participation_id for update;
    if item.status <> 'pending' then raise exception 'Request is no longer pending'; end if;
    update public.order_participants set status = p_new_status, updated_at = now() where id = p_participation_id;
    if p_new_status = 'rejected' then update public.group_orders set participants_count = greatest(1,participants_count-1) where id = parent_id; end if;
  else
    raise exception 'Invalid listing type';
  end if;
end;
$$;

create or replace function public.cancel_listing(p_listing_type text, p_listing_id uuid)
returns void language plpgsql security definer set search_path = public
as $$
declare listing_updated boolean;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_listing_type = 'ride' then
    update public.rides set status = 'cancelled', updated_at = now()
    where id = p_listing_id and created_by = auth.uid() and status = 'open';
    listing_updated := found;
    if listing_updated then
      insert into public.notifications(user_id,title,body)
      select user_id,'Ride cancelled','A ride you joined has been cancelled.'
      from public.ride_participants where ride_id=p_listing_id and status in ('pending','approved');
      update public.ride_participants set status='cancelled',updated_at=now()
      where ride_id=p_listing_id and status in ('pending','approved');
    end if;
  elsif p_listing_type = 'order' then
    update public.group_orders set status = 'cancelled', updated_at = now()
    where id = p_listing_id and created_by = auth.uid() and status = 'open';
    listing_updated := found;
    if listing_updated then
      insert into public.notifications(user_id,title,body)
      select user_id,'Order cancelled','A group order you joined has been cancelled.'
      from public.order_participants where order_id=p_listing_id and status in ('pending','approved');
      update public.order_participants set status='cancelled',updated_at=now()
      where order_id=p_listing_id and status in ('pending','approved');
    end if;
  else
    raise exception 'Invalid listing type';
  end if;
  if not listing_updated then raise exception 'Listing not found or you are not its organiser'; end if;
end;
$$;

create or replace function public.notify_participation_change()
returns trigger language plpgsql security definer set search_path = public
as $$
declare owner_id uuid; listing_title text; listing_kind text; recipient uuid;
begin
  if tg_table_name = 'ride_participants' then
    select created_by,title into owner_id,listing_title from public.rides where id = new.ride_id;
    listing_kind := 'ride';
  else
    select created_by,title into owner_id,listing_title from public.group_orders where id = new.order_id;
    listing_kind := 'order';
  end if;
  if tg_op = 'INSERT' then
    insert into public.notifications(user_id,title,body) values (owner_id,'New participation request','Someone requested to join your '||listing_kind||': '||listing_title);
  elsif new.status is distinct from old.status and new.status in ('approved','rejected') then
    insert into public.notifications(user_id,title,body) values (new.user_id,'Request '||new.status,'Your request for '||listing_title||' was '||new.status||'.');
  end if;
  return new;
end;
$$;

drop trigger if exists ride_participant_notifications on public.ride_participants;
create trigger ride_participant_notifications after insert or update of status on public.ride_participants
for each row execute procedure public.notify_participation_change();
drop trigger if exists order_participant_notifications on public.order_participants;
create trigger order_participant_notifications after insert or update of status on public.order_participants
for each row execute procedure public.notify_participation_change();

alter table public.profiles enable row level security;
alter table public.communities enable row level security;
alter table public.community_members enable row level security;
alter table public.rides enable row level security;
alter table public.group_orders enable row level security;
alter table public.ride_participants enable row level security;
alter table public.order_participants enable row level security;
alter table public.notifications enable row level security;
alter table public.reports enable row level security;
alter table public.blocks enable row level security;
alter table public.platform_admins enable row level security;

drop policy if exists "profiles readable within shared communities" on public.profiles;
create policy "profiles readable within shared communities" on public.profiles for select to authenticated
using (id = auth.uid() or public.have_shared_community(id));
drop policy if exists "users update own profile" on public.profiles;
create policy "users update own profile" on public.profiles for update to authenticated
using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "signed in users discover communities" on public.communities;
create policy "signed in users discover communities" on public.communities for select to authenticated using (true);
drop policy if exists "members and admins create communities" on public.communities;
create policy "members and admins create communities" on public.communities for update to authenticated
using (public.is_community_admin(id)) with check (public.is_community_admin(id));

drop policy if exists "members see relevant memberships" on public.community_members;
create policy "members see relevant memberships" on public.community_members for select to authenticated
using (user_id = auth.uid() or public.is_community_admin(community_id));

drop policy if exists "active members read rides" on public.rides;
create policy "active members read rides" on public.rides for select to authenticated
using (public.is_active_member(community_id) and (not women_only or public.circle_her_enabled())
  and not exists (select 1 from public.blocks where (blocker_id=auth.uid() and blocked_id=created_by) or (blocker_id=created_by and blocked_id=auth.uid())));
drop policy if exists "eligible members create rides" on public.rides;
create policy "eligible members create rides" on public.rides for insert to authenticated
with check (created_by = auth.uid() and seats_taken = 0 and status = 'open' and departure_at > now()
  and public.is_active_member(community_id) and (not women_only or public.circle_her_enabled()));
drop policy if exists "active members read orders" on public.group_orders;
create policy "active members read orders" on public.group_orders for select to authenticated
using (public.is_active_member(community_id) and (not women_only or public.circle_her_enabled())
  and not exists (select 1 from public.blocks where (blocker_id=auth.uid() and blocked_id=created_by) or (blocker_id=created_by and blocked_id=auth.uid())));
drop policy if exists "eligible members create orders" on public.group_orders;
create policy "eligible members create orders" on public.group_orders for insert to authenticated
with check (created_by = auth.uid() and participants_count = 1 and status = 'open' and deadline > now()
  and public.is_active_member(community_id) and (not women_only or public.circle_her_enabled()));

drop policy if exists "participants and listing owners read ride participants" on public.ride_participants;
create policy "participants and listing owners read ride participants" on public.ride_participants for select to authenticated
using (user_id = auth.uid() or exists (select 1 from public.rides where id = ride_id and created_by = auth.uid()));
drop policy if exists "participants and listing owners read order participants" on public.order_participants;
create policy "participants and listing owners read order participants" on public.order_participants for select to authenticated
using (user_id = auth.uid() or exists (select 1 from public.group_orders where id = order_id and created_by = auth.uid()));

drop policy if exists "users read own notifications" on public.notifications;
create policy "users read own notifications" on public.notifications for select to authenticated using (user_id = auth.uid());
drop policy if exists "users update own notifications" on public.notifications;
create policy "users update own notifications" on public.notifications for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "users create reports" on public.reports;
create policy "users create reports" on public.reports for insert to authenticated with check (reporter_id = auth.uid());
drop policy if exists "users see own reports" on public.reports;
create policy "users see reports they can review" on public.reports for select to authenticated
using (reporter_id = auth.uid() or public.is_platform_admin());
drop policy if exists "platform admins resolve reports" on public.reports;
create policy "platform admins resolve reports" on public.reports for update to authenticated
using (public.is_platform_admin()) with check (public.is_platform_admin());

drop policy if exists "users manage their blocks" on public.blocks;
create policy "users manage their blocks" on public.blocks for all to authenticated
using (blocker_id = auth.uid()) with check (blocker_id = auth.uid());

grant usage on schema public to anon, authenticated;
grant select, update on public.profiles to authenticated;
grant select, update on public.communities to authenticated;
grant select on public.community_members to authenticated;
grant select, insert on public.rides, public.group_orders to authenticated;
grant select on public.ride_participants, public.order_participants to authenticated;
grant select, update on public.notifications to authenticated;
grant select, insert on public.reports to authenticated;
grant update (status) on public.reports to authenticated;
grant select, insert, delete on public.blocks to authenticated;
grant execute on function public.create_community(text,text,text) to authenticated;
grant execute on function public.join_community(uuid) to authenticated;
grant execute on function public.list_community_requests(uuid) to authenticated;
grant execute on function public.manage_community_request(uuid,uuid,boolean) to authenticated;
grant execute on function public.join_listing(text,uuid,text) to authenticated;
grant execute on function public.leave_listing(text,uuid) to authenticated;
grant execute on function public.manage_participation(text,uuid,text) to authenticated;
grant execute on function public.cancel_listing(text,uuid) to authenticated;
grant execute on function public.is_platform_admin() to authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname='supabase_realtime') then
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='rides') then
      alter publication supabase_realtime add table public.rides;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='group_orders') then
      alter publication supabase_realtime add table public.group_orders;
    end if;
    if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='notifications') then
      alter publication supabase_realtime add table public.notifications;
    end if;
  end if;
end $$;

insert into public.communities(name,community_type,description,join_mode)
values ('RV Community','college','RVCE campus community','open')
on conflict (lower(name)) do nothing;
