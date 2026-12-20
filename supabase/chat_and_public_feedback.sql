create table if not exists public.private_contacts (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  phone text not null check (char_length(phone) between 7 and 32),
  updated_at timestamptz not null default now()
);

create table if not exists public.contact_exchanges (
  listing_type text not null check (listing_type in ('ride','order')),
  listing_id uuid not null,
  user_one uuid not null references public.profiles(id) on delete cascade,
  user_two uuid not null references public.profiles(id) on delete cascade,
  user_one_consented boolean not null default false,
  user_two_consented boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (listing_type, listing_id, user_one, user_two),
  check (user_one < user_two)
);

create table if not exists public.activity_messages (
  id uuid primary key default gen_random_uuid(),
  listing_type text not null check (listing_type in ('ride','order')),
  listing_id uuid not null,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 2000),
  created_at timestamptz not null default now(),
  check (sender_id <> recipient_id)
);

create index if not exists activity_messages_pair_idx
  on public.activity_messages (listing_type, listing_id, sender_id, recipient_id, created_at);

create table if not exists public.app_feedback (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  stars integer not null check (stars between 1 and 5),
  comment text not null check (char_length(comment) between 2 and 1200),
  first_name text,
  is_public boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((is_public and first_name is not null) or (not is_public and first_name is null))
);

alter table public.private_contacts enable row level security;
alter table public.contact_exchanges enable row level security;
alter table public.activity_messages enable row level security;
alter table public.app_feedback enable row level security;

revoke all on table public.private_contacts, public.contact_exchanges, public.activity_messages, public.app_feedback
  from public, anon, authenticated;
grant select on table public.activity_messages to authenticated;

create or replace function public.is_activity_chat_pair(
  p_listing_type text, p_listing_id uuid, p_user_one uuid, p_user_two uuid
)
returns boolean
language sql stable security definer set search_path = public
as $$
  select auth.uid() is not null
    and p_listing_id is not null
    and p_user_one is not null
    and p_user_two is not null
    and auth.uid() in (p_user_one, p_user_two)
    and p_user_one <> p_user_two
    and not exists (
      select 1 from public.blocks
      where (blocker_id = p_user_one and blocked_id = p_user_two)
         or (blocker_id = p_user_two and blocked_id = p_user_one)
    )
    and case p_listing_type
      when 'ride' then exists (
        select 1 from public.rides r
        join public.ride_participants rp on rp.ride_id = r.id
        where r.id = p_listing_id and r.status in ('open','completed')
          and rp.status in ('approved','completed')
          and ((r.created_by = p_user_one and rp.user_id = p_user_two)
            or (r.created_by = p_user_two and rp.user_id = p_user_one))
      )
      when 'order' then exists (
        select 1 from public.group_orders o
        join public.order_participants op on op.order_id = o.id
        where o.id = p_listing_id and o.status in ('open','completed')
          and op.status in ('approved','completed')
          and ((o.created_by = p_user_one and op.user_id = p_user_two)
            or (o.created_by = p_user_two and op.user_id = p_user_one))
      )
      else false
    end;
$$;
revoke all on function public.is_activity_chat_pair(text,uuid,uuid,uuid) from public, anon;
grant execute on function public.is_activity_chat_pair(text,uuid,uuid,uuid) to authenticated;

drop policy if exists "approved activity pairs read messages" on public.activity_messages;
create policy "approved activity pairs read messages" on public.activity_messages
  for select to authenticated
  using (
    (sender_id = auth.uid() or recipient_id = auth.uid())
    and public.is_activity_chat_pair(listing_type, listing_id, sender_id, recipient_id)
  );

create or replace function public.get_activity_chats()
returns table (
  listing_type text, listing_id uuid, listing_title text,
  other_user_id uuid, other_name text, activity_at timestamptz
)
language sql stable security definer set search_path = public
as $$
  select 'ride'::text, r.id, r.title, rp.user_id, p.display_name, r.departure_at
  from public.rides r
  join public.ride_participants rp on rp.ride_id = r.id and rp.status in ('approved','completed')
  join public.profiles p on p.id = rp.user_id
  where r.created_by = auth.uid() and r.status in ('open','completed')
    and public.is_activity_chat_pair('ride', r.id, r.created_by, rp.user_id)
  union all
  select 'ride'::text, r.id, r.title, r.created_by, p.display_name, r.departure_at
  from public.ride_participants rp
  join public.rides r on r.id = rp.ride_id and r.status in ('open','completed')
  join public.profiles p on p.id = r.created_by
  where rp.user_id = auth.uid() and rp.status in ('approved','completed')
    and public.is_activity_chat_pair('ride', r.id, r.created_by, rp.user_id)
  union all
  select 'order'::text, o.id, o.title, op.user_id, p.display_name, o.deadline
  from public.group_orders o
  join public.order_participants op on op.order_id = o.id and op.status in ('approved','completed')
  join public.profiles p on p.id = op.user_id
  where o.created_by = auth.uid() and o.status in ('open','completed')
    and public.is_activity_chat_pair('order', o.id, o.created_by, op.user_id)
  union all
  select 'order'::text, o.id, o.title, o.created_by, p.display_name, o.deadline
  from public.order_participants op
  join public.group_orders o on o.id = op.order_id and o.status in ('open','completed')
  join public.profiles p on p.id = o.created_by
  where op.user_id = auth.uid() and op.status in ('approved','completed')
    and public.is_activity_chat_pair('order', o.id, o.created_by, op.user_id);
$$;
revoke all on function public.get_activity_chats() from public, anon;
grant execute on function public.get_activity_chats() to authenticated;

create or replace function public.send_activity_message(
  p_listing_type text, p_listing_id uuid, p_recipient_id uuid, p_body text
)
returns uuid
language plpgsql security definer set search_path = public
as $$
declare message_id uuid; clean_body text;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  clean_body := trim(p_body);
  if clean_body is null or char_length(clean_body) not between 1 and 2000 then
    raise exception 'Messages must contain 1 to 2000 characters';
  end if;
  if not public.is_activity_chat_pair(p_listing_type, p_listing_id, auth.uid(), p_recipient_id) then
    raise exception 'Chat is available only between approved activity partners';
  end if;
  if exists (
    select 1 from public.activity_messages
    where sender_id = auth.uid() and created_at > now() - interval '1 second'
  ) then raise exception 'Please wait a moment before sending another message'; end if;
  insert into public.activity_messages (listing_type, listing_id, sender_id, recipient_id, body)
  values (p_listing_type, p_listing_id, auth.uid(), p_recipient_id, clean_body)
  returning id into message_id;
  return message_id;
end;
$$;
revoke all on function public.send_activity_message(text,uuid,uuid,text) from public, anon;
grant execute on function public.send_activity_message(text,uuid,uuid,text) to authenticated;

create or replace function public.notify_activity_message()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.notifications(user_id, title, body)
  values (new.recipient_id, 'New chat message', 'You received a new message about an approved shared activity.');
  return new;
end;
$$;
revoke all on function public.notify_activity_message() from public, anon, authenticated;

drop trigger if exists activity_message_notification on public.activity_messages;
create trigger activity_message_notification after insert on public.activity_messages
for each row execute procedure public.notify_activity_message();

create or replace function public.save_private_contact(p_phone text)
returns void
language plpgsql security definer set search_path = public
as $$
declare clean_phone text;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  clean_phone := nullif(trim(p_phone), '');
  if clean_phone is null then
    delete from public.private_contacts where user_id = auth.uid();
    update public.contact_exchanges set user_one_consented = false, updated_at = now()
    where user_one = auth.uid() and user_one_consented;
    update public.contact_exchanges set user_two_consented = false, updated_at = now()
    where user_two = auth.uid() and user_two_consented;
    return;
  end if;
  if char_length(clean_phone) not between 7 and 32
    or clean_phone !~ '^\+?[0-9][0-9[:space:]().-]{5,30}$' then
    raise exception 'Enter a valid phone number, or leave it blank to remove it';
  end if;
  insert into public.private_contacts(user_id, phone, updated_at)
  values (auth.uid(), clean_phone, now())
  on conflict (user_id) do update set phone = excluded.phone, updated_at = now();
  update public.contact_exchanges set user_one_consented = false, updated_at = now()
  where user_one = auth.uid() and user_one_consented;
  update public.contact_exchanges set user_two_consented = false, updated_at = now()
  where user_two = auth.uid() and user_two_consented;
end;
$$;
revoke all on function public.save_private_contact(text) from public, anon;
grant execute on function public.save_private_contact(text) to authenticated;

create or replace function public.request_contact_exchange(
  p_listing_type text, p_listing_id uuid, p_other_user_id uuid
)
returns void
language plpgsql security definer set search_path = public
as $$
declare first_user uuid; second_user uuid;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if not public.is_activity_chat_pair(p_listing_type, p_listing_id, auth.uid(), p_other_user_id) then
    raise exception 'Contact exchange is available only between approved activity partners';
  end if;
  if not exists (select 1 from public.private_contacts where user_id = auth.uid())
    or not exists (select 1 from public.private_contacts where user_id = p_other_user_id) then
    raise exception 'Both people must save a phone number before requesting an exchange';
  end if;
  first_user := least(auth.uid(), p_other_user_id);
  second_user := greatest(auth.uid(), p_other_user_id);
  insert into public.contact_exchanges(
    listing_type, listing_id, user_one, user_two, user_one_consented, user_two_consented, updated_at
  ) values (
    p_listing_type, p_listing_id, first_user, second_user,
    auth.uid() = first_user, auth.uid() = second_user, now()
  )
  on conflict (listing_type, listing_id, user_one, user_two) do update set
    user_one_consented = case when auth.uid() = first_user then true else contact_exchanges.user_one_consented end,
    user_two_consented = case when auth.uid() = second_user then true else contact_exchanges.user_two_consented end,
    updated_at = now();
  insert into public.notifications(user_id, title, body)
  values (p_other_user_id, 'Contact exchange requested', 'An approved activity partner wants to exchange phone numbers.');
end;
$$;
revoke all on function public.request_contact_exchange(text,uuid,uuid) from public, anon;
grant execute on function public.request_contact_exchange(text,uuid,uuid) to authenticated;

create or replace function public.respond_contact_exchange(
  p_listing_type text, p_listing_id uuid, p_other_user_id uuid, p_share boolean
)
returns void
language plpgsql security definer set search_path = public
as $$
declare first_user uuid; second_user uuid; other_consented boolean;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if not public.is_activity_chat_pair(p_listing_type, p_listing_id, auth.uid(), p_other_user_id) then
    raise exception 'Contact exchange is available only between approved activity partners';
  end if;
  first_user := least(auth.uid(), p_other_user_id);
  second_user := greatest(auth.uid(), p_other_user_id);
  if p_share and (
    not exists (select 1 from public.private_contacts where user_id = auth.uid())
    or not exists (select 1 from public.private_contacts where user_id = p_other_user_id)
  ) then raise exception 'Both people must save a phone number before sharing'; end if;
  update public.contact_exchanges set
    user_one_consented = case when auth.uid() = first_user then p_share else user_one_consented end,
    user_two_consented = case when auth.uid() = second_user then p_share else user_two_consented end,
    updated_at = now()
  where listing_type = p_listing_type and listing_id = p_listing_id
    and user_one = first_user and user_two = second_user;
  if not found then raise exception 'There is no contact exchange request to respond to'; end if;
  if p_share then
    select (user_one_consented and user_two_consented) into other_consented
    from public.contact_exchanges
    where listing_type = p_listing_type and listing_id = p_listing_id
      and user_one = first_user and user_two = second_user;
    insert into public.notifications(user_id, title, body)
    values (
      p_other_user_id,
      case when other_consented then 'Contact exchange accepted' else 'Contact exchange consent updated' end,
      case when other_consented then 'Both people agreed to share phone numbers in the activity chat.' else 'Your activity partner agreed to the contact exchange.' end
    );
  else
    insert into public.notifications(user_id, title, body)
    values (p_other_user_id, 'Contact exchange declined', 'Your activity partner did not agree to share phone numbers.');
  end if;
end;
$$;
revoke all on function public.respond_contact_exchange(text,uuid,uuid,boolean) from public, anon;
grant execute on function public.respond_contact_exchange(text,uuid,uuid,boolean) to authenticated;

create or replace function public.get_contact_exchange(
  p_listing_type text, p_listing_id uuid, p_other_user_id uuid
)
returns table (
  my_consented boolean, other_consented boolean, my_phone text, other_phone text
)
language plpgsql stable security definer set search_path = public
as $$
declare first_user uuid; second_user uuid; consent_one boolean := false; consent_two boolean := false;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if not public.is_activity_chat_pair(p_listing_type, p_listing_id, auth.uid(), p_other_user_id) then
    raise exception 'Contact details are available only to approved activity partners';
  end if;
  first_user := least(auth.uid(), p_other_user_id);
  second_user := greatest(auth.uid(), p_other_user_id);
  select x.user_one_consented, x.user_two_consented into consent_one, consent_two
  from public.contact_exchanges x
  where x.listing_type = p_listing_type and x.listing_id = p_listing_id
    and x.user_one = first_user and x.user_two = second_user;
  consent_one := coalesce(consent_one, false);
  consent_two := coalesce(consent_two, false);
  return query select
    case when auth.uid() = first_user then consent_one else consent_two end,
    case when auth.uid() = first_user then consent_two else consent_one end,
    case when consent_one and consent_two then
      (select c.phone from public.private_contacts c where c.user_id = auth.uid()) else null end,
    case when consent_one and consent_two then
      (select c.phone from public.private_contacts c where c.user_id = p_other_user_id) else null end;
end;
$$;
revoke all on function public.get_contact_exchange(text,uuid,uuid) from public, anon;
grant execute on function public.get_contact_exchange(text,uuid,uuid) to authenticated;

create or replace function public.submit_app_feedback(
  p_stars integer, p_comment text, p_publish boolean
)
returns void
language plpgsql security definer set search_path = public
as $$
declare clean_comment text; reviewer_first_name text;
begin
  if auth.uid() is null then raise exception 'Sign in is required'; end if;
  if p_publish is null then raise exception 'Choose whether your feedback can be published'; end if;
  if p_stars is null or p_stars not between 1 and 5 then raise exception 'Choose a rating from 1 to 5 stars'; end if;
  clean_comment := trim(p_comment);
  if clean_comment is null or char_length(clean_comment) not between 2 and 1200 then
    raise exception 'Feedback must contain 2 to 1200 characters';
  end if;
  if p_publish then
    select split_part(regexp_replace(trim(display_name), '\s+', ' ', 'g'), ' ', 1)
    into reviewer_first_name
    from public.profiles where id = auth.uid();
    if reviewer_first_name is null or reviewer_first_name = '' then
      raise exception 'Add a display name to your profile before publishing a review';
    end if;
  end if;
  insert into public.app_feedback(user_id, stars, comment, first_name, is_public, updated_at)
  values (auth.uid(), p_stars, clean_comment, reviewer_first_name, p_publish, now())
  on conflict (user_id) do update set
    stars = excluded.stars,
    comment = excluded.comment,
    first_name = excluded.first_name,
    is_public = excluded.is_public,
    updated_at = now();
end;
$$;
revoke all on function public.submit_app_feedback(integer,text,boolean) from public, anon;
grant execute on function public.submit_app_feedback(integer,text,boolean) to authenticated;

create or replace function public.get_my_app_feedback()
returns table(stars integer, comment text, is_public boolean)
language sql stable security definer set search_path = public
as $$
  select f.stars, f.comment, f.is_public
  from public.app_feedback f where f.user_id = auth.uid();
$$;
revoke all on function public.get_my_app_feedback() from public, anon;
grant execute on function public.get_my_app_feedback() to authenticated;

create or replace function public.list_public_feedback()
returns table(first_name text, stars integer, comment text, created_at timestamptz)
language sql stable security definer set search_path = public
as $$
  select f.first_name, f.stars, f.comment, f.updated_at
  from public.app_feedback f
  where f.is_public and f.first_name is not null
  order by f.updated_at desc
  limit 50;
$$;
revoke all on function public.list_public_feedback() from public;
grant execute on function public.list_public_feedback() to anon, authenticated;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
    and not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'activity_messages'
    ) then
    alter publication supabase_realtime add table public.activity_messages;
  end if;
end $$;
