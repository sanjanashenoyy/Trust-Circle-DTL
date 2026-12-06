alter table public.communities alter column community_type set default 'college';
alter table public.communities alter column join_mode set default 'open';

update public.communities
set community_type = 'college', join_mode = 'open'
where lower(name) in ('rvce', 'rv community');

update public.community_members
set status = 'active'
where status = 'pending'
  and community_id in (select id from public.communities where lower(name) in ('rvce', 'rv community'));

drop function if exists public.create_community(text, text, text);
create or replace function public.create_community(
  p_name text,
  p_description text default null,
  p_community_type text default 'college',
  p_join_mode text default 'open'
)
returns uuid language plpgsql security definer set search_path = public
as $$
declare community_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_join_mode not in ('open','approval') then raise exception 'Choose open or approval-based membership'; end if;
  insert into public.communities (name, description, community_type, join_mode, created_by)
  values (trim(p_name), nullif(trim(p_description), ''), p_community_type, p_join_mode, auth.uid())
  returning id into community_id;
  insert into public.community_members (community_id, user_id, role, status)
  values (community_id, auth.uid(), 'admin', 'active');
  return community_id;
end;
$$;
revoke all on function public.create_community(text,text,text,text) from public, anon;
grant execute on function public.create_community(text,text,text,text) to authenticated;

create or replace function public.update_ride(
  p_ride_id uuid,
  p_title text,
  p_from_location text,
  p_to_location text,
  p_departure_at timestamptz,
  p_seats_total integer,
  p_price_per_person numeric,
  p_note text,
  p_women_only boolean
)
returns void language plpgsql security definer set search_path = public
as $$
declare item public.rides%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  select * into item from public.rides where id=p_ride_id and created_by=auth.uid() for update;
  if not found then raise exception 'Ride not found or you are not its organiser'; end if;
  if item.status <> 'open' or item.departure_at <= now() then raise exception 'This ride can no longer be edited'; end if;
  if p_departure_at <= now() then raise exception 'Choose a departure time in the future'; end if;
  if p_seats_total < item.seats_taken then raise exception 'Seats cannot be reduced below confirmed/requested participation'; end if;
  if p_women_only and not public.circle_her_enabled() then raise exception 'Enable Circle Her before making this a Circle Her ride'; end if;
  if p_women_only and exists (
    select 1 from public.ride_participants rp join public.profiles p on p.id=rp.user_id
    where rp.ride_id=p_ride_id and rp.status in ('pending','approved') and not p.circle_her_opt_in
  ) then raise exception 'Cannot restrict this ride while non-opted-in users have requests'; end if;
  update public.rides set
    title=trim(p_title), from_location=trim(p_from_location), to_location=trim(p_to_location),
    departure_at=p_departure_at, seats_total=p_seats_total, price_per_person=p_price_per_person,
    note=nullif(trim(p_note),''), women_only=p_women_only, updated_at=now()
  where id=p_ride_id;
end;
$$;
revoke all on function public.update_ride(uuid,text,text,text,timestamptz,integer,numeric,text,boolean) from public, anon;

create or replace function public.update_group_order(
  p_order_id uuid,
  p_title text,
  p_order_type text,
  p_store_name text,
  p_delivery_location text,
  p_details text,
  p_deadline timestamptz,
  p_participant_limit integer,
  p_estimated_total numeric,
  p_women_only boolean
)
returns void language plpgsql security definer set search_path = public
as $$
declare item public.group_orders%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  select * into item from public.group_orders where id=p_order_id and created_by=auth.uid() for update;
  if not found then raise exception 'Order not found or you are not its organiser'; end if;
  if item.status <> 'open' or item.deadline <= now() then raise exception 'This order can no longer be edited'; end if;
  if p_deadline <= now() then raise exception 'Choose a deadline in the future'; end if;
  if p_participant_limit < item.participants_count then raise exception 'Participant limit cannot be below current participation'; end if;
  if p_women_only and not public.circle_her_enabled() then raise exception 'Enable Circle Her before making this a Circle Her order'; end if;
  if p_women_only and exists (
    select 1 from public.order_participants op join public.profiles p on p.id=op.user_id
    where op.order_id=p_order_id and op.status in ('pending','approved') and not p.circle_her_opt_in
  ) then raise exception 'Cannot restrict this order while non-opted-in users have requests'; end if;
  update public.group_orders set
    title=trim(p_title), order_type=p_order_type, store_name=trim(p_store_name),
    delivery_location=trim(p_delivery_location), details=nullif(trim(p_details),''),
    deadline=p_deadline, participant_limit=p_participant_limit, estimated_total=p_estimated_total,
    women_only=p_women_only, updated_at=now()
  where id=p_order_id;
end;
$$;
revoke all on function public.update_group_order(uuid,text,text,text,text,text,timestamptz,integer,numeric,boolean) from public, anon;

grant execute on function public.update_ride(uuid,text,text,text,timestamptz,integer,numeric,text,boolean) to authenticated;
grant execute on function public.update_group_order(uuid,text,text,text,text,text,timestamptz,integer,numeric,boolean) to authenticated;

create table if not exists public.activity_confirmations (
  listing_type text not null check (listing_type in ('ride','order')),
  listing_id uuid not null,
  user_id uuid not null references public.profiles(id) on delete cascade,
  other_user_id uuid not null references public.profiles(id) on delete cascade,
  confirmed_at timestamptz not null default now(),
  primary key (listing_type, listing_id, user_id, other_user_id),
  check (user_id <> other_user_id)
);

create table if not exists public.member_ratings (
  id uuid primary key default gen_random_uuid(),
  listing_type text not null check (listing_type in ('ride','order')),
  listing_id uuid not null,
  rater_id uuid not null references public.profiles(id) on delete cascade,
  ratee_id uuid not null references public.profiles(id) on delete cascade,
  stars integer not null check (stars between 1 and 5),
  comment text check (comment is null or char_length(comment) <= 500),
  created_at timestamptz not null default now(),
  unique (listing_type,listing_id,rater_id,ratee_id),
  check (rater_id <> ratee_id)
);

alter table public.activity_confirmations enable row level security;
alter table public.member_ratings enable row level security;

create or replace function public.is_listing_participant(p_listing_type text,p_listing_id uuid,p_user_id uuid)
returns boolean language sql stable security definer set search_path=public
as $$
  select case p_listing_type
    when 'ride' then exists (
      select 1 from public.rides r where r.id=p_listing_id and r.created_by=p_user_id and r.status in ('open','completed')
      union all
      select 1 from public.ride_participants rp join public.rides r on r.id=rp.ride_id
      where r.id=p_listing_id and rp.user_id=p_user_id and rp.status in ('approved','completed') and r.status in ('open','completed')
    )
    when 'order' then exists (
      select 1 from public.group_orders o where o.id=p_listing_id and o.created_by=p_user_id and o.status in ('open','completed')
      union all
      select 1 from public.order_participants op join public.group_orders o on o.id=op.order_id
      where o.id=p_listing_id and op.user_id=p_user_id and op.status in ('approved','completed') and o.status in ('open','completed')
    )
    else false
  end;
$$;
revoke all on function public.is_listing_participant(text,uuid,uuid) from public, anon;

create or replace function public.confirm_shared_activity(p_listing_type text,p_listing_id uuid,p_other_user_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
declare activity_end timestamptz; inserted_count integer;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_listing_type='ride' then
    select departure_at into activity_end from public.rides where id=p_listing_id and status in ('open','completed');
  elsif p_listing_type='order' then
    select deadline into activity_end from public.group_orders where id=p_listing_id and status in ('open','completed');
  else raise exception 'Invalid activity type';
  end if;
  if activity_end is null or activity_end > now() then raise exception 'Confirmations open after the scheduled activity time'; end if;
  if p_other_user_id=auth.uid() or not public.is_listing_participant(p_listing_type,p_listing_id,auth.uid())
    or not public.is_listing_participant(p_listing_type,p_listing_id,p_other_user_id) then
    raise exception 'Only approved people in this activity can confirm each other';
  end if;
  insert into public.activity_confirmations(listing_type,listing_id,user_id,other_user_id)
  values (p_listing_type,p_listing_id,auth.uid(),p_other_user_id) on conflict do nothing;
  get diagnostics inserted_count = row_count;
  if inserted_count = 0 then return; end if;
  if exists (select 1 from public.activity_confirmations c where c.listing_type=p_listing_type and c.listing_id=p_listing_id
    and c.user_id=p_other_user_id and c.other_user_id=auth.uid()) then
    insert into public.notifications(user_id,title,body)
    values (auth.uid(),'Shared activity confirmed','You and another participant confirmed this activity. You can now rate each other.');
    insert into public.notifications(user_id,title,body)
    values (p_other_user_id,'Shared activity confirmed','You and another participant confirmed this activity. You can now rate each other.');
  else
    insert into public.notifications(user_id,title,body)
    values (p_other_user_id,'Confirm shared activity','A participant says you completed an activity together. Confirm it to unlock mutual ratings.');
  end if;
end;
$$;
revoke all on function public.confirm_shared_activity(text,uuid,uuid) from public, anon;

create or replace function public.get_review_partners()
returns table(
  listing_type text,
  listing_id uuid,
  listing_title text,
  other_user_id uuid,
  other_name text,
  my_confirmed boolean,
  other_confirmed boolean,
  already_rated boolean
)
language sql stable security definer set search_path=public
as $$
  with people as (
    select 'ride'::text as kind,r.id,r.title,r.created_by as user_id,p.display_name,r.departure_at as activity_at,r.status
    from public.rides r join public.profiles p on p.id=r.created_by
    where r.departure_at<=now() and r.status in ('open','completed')
    union all
    select 'ride',r.id,r.title,rp.user_id,p.display_name,r.departure_at,r.status
    from public.rides r join public.ride_participants rp on rp.ride_id=r.id
      join public.profiles p on p.id=rp.user_id
    where r.departure_at<=now() and r.status in ('open','completed') and rp.status in ('approved','completed')
    union all
    select 'order',o.id,o.title,o.created_by,p.display_name,o.deadline,o.status
    from public.group_orders o join public.profiles p on p.id=o.created_by
    where o.deadline<=now() and o.status in ('open','completed')
    union all
    select 'order',o.id,o.title,op.user_id,p.display_name,o.deadline,o.status
    from public.group_orders o join public.order_participants op on op.order_id=o.id
      join public.profiles p on p.id=op.user_id
    where o.deadline<=now() and o.status in ('open','completed') and op.status in ('approved','completed')
  ), candidates as (
    select distinct mine.kind,mine.id,mine.title,others.user_id,others.display_name
    from people mine join people others on others.kind=mine.kind and others.id=mine.id and others.user_id<>mine.user_id
    where mine.user_id=auth.uid()
  )
  select c.kind,c.id,c.title,c.user_id,c.display_name,
    exists(select 1 from public.activity_confirmations ac where ac.listing_type=c.kind and ac.listing_id=c.id and ac.user_id=auth.uid() and ac.other_user_id=c.user_id),
    exists(select 1 from public.activity_confirmations ac where ac.listing_type=c.kind and ac.listing_id=c.id and ac.user_id=c.user_id and ac.other_user_id=auth.uid()),
    exists(select 1 from public.member_ratings mr where mr.listing_type=c.kind and mr.listing_id=c.id and mr.rater_id=auth.uid() and mr.ratee_id=c.user_id)
  from candidates c order by c.title,c.display_name;
$$;
revoke all on function public.get_review_partners() from public, anon;
grant execute on function public.get_review_partners() to authenticated;

create or replace function public.submit_member_rating(
  p_listing_type text,p_listing_id uuid,p_ratee_id uuid,p_stars integer,p_comment text default null
)
returns void language plpgsql security definer set search_path=public
as $$
declare eligible boolean;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_stars not between 1 and 5 then raise exception 'Choose a rating from 1 to 5 stars'; end if;
  select exists(
    select 1 from public.activity_confirmations a
    join public.activity_confirmations b on b.listing_type=a.listing_type and b.listing_id=a.listing_id
      and b.user_id=a.other_user_id and b.other_user_id=a.user_id
    where a.listing_type=p_listing_type and a.listing_id=p_listing_id
      and a.user_id=auth.uid() and a.other_user_id=p_ratee_id
  ) into eligible;
  if not eligible then raise exception 'Both participants must confirm before a rating'; end if;
  insert into public.member_ratings(listing_type,listing_id,rater_id,ratee_id,stars,comment)
  values (p_listing_type,p_listing_id,auth.uid(),p_ratee_id,p_stars,nullif(trim(p_comment),''));
  insert into public.notifications(user_id,title,body)
  values (p_ratee_id,'New community rating','A participant left you a star rating after a shared activity.');
end;
$$;
revoke all on function public.submit_member_rating(text,uuid,uuid,integer,text) from public, anon;

create or replace function public.get_rating_summaries(p_user_ids uuid[])
returns table(user_id uuid,average_stars numeric,rating_count bigint)
language sql stable security definer set search_path=public
as $$
  select r.ratee_id,round(avg(r.stars)::numeric,1),count(*)
  from public.member_ratings r
  where r.ratee_id=any(p_user_ids) and public.have_shared_community(r.ratee_id)
  group by r.ratee_id;
$$;
revoke all on function public.get_rating_summaries(uuid[]) from public, anon;
grant execute on function public.get_rating_summaries(uuid[]) to authenticated;

create or replace function public.notify_listing_update()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if new.updated_at is distinct from old.updated_at then
    if tg_table_name='rides' then
      insert into public.notifications(user_id,title,body)
      select distinct user_id,'Ride updated','The organiser updated a ride you have joined.'
      from public.ride_participants where ride_id=new.id and status in ('pending','approved');
    else
      insert into public.notifications(user_id,title,body)
      select distinct user_id,'Order updated','The organiser updated an order you have joined.'
      from public.order_participants where order_id=new.id and status in ('pending','approved');
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists rides_notify_updated on public.rides;
create trigger rides_notify_updated after update of updated_at on public.rides
for each row execute procedure public.notify_listing_update();
drop trigger if exists orders_notify_updated on public.group_orders;
create trigger orders_notify_updated after update of updated_at on public.group_orders
for each row execute procedure public.notify_listing_update();

grant execute on function public.confirm_shared_activity(text,uuid,uuid) to authenticated;
grant execute on function public.submit_member_rating(text,uuid,uuid,integer,text) to authenticated;
