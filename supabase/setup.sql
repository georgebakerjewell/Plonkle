-- Plonkle: Supabase database setup
-- Paste this whole file into Supabase > SQL Editor and press Run. Safe to run again.
-- Tables are locked down (row level security on). The app only talks to the
-- database through the functions below, which check who is signed in.

create schema if not exists extensions;
create extension if not exists citext with schema extensions;

-- ---------- Tables ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users on delete cascade,
  username extensions.citext unique not null check (username ~ '^[a-z0-9_]{3,20}$'),
  display_name text not null check (char_length(display_name) between 1 and 40),
  created_at timestamptz not null default now()
);

create table if not exists public.groups (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 40),
  owner_id uuid not null references public.profiles on delete cascade,
  invite_code text unique not null default substr(md5(gen_random_uuid()::text), 1, 10),
  created_at timestamptz not null default now()
);

create table if not exists public.group_members (
  group_id uuid not null references public.groups on delete cascade,
  user_id uuid not null references public.profiles on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
create index if not exists group_members_user on public.group_members (user_id);

create table if not exists public.group_invites (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups on delete cascade,
  invitee_id uuid not null references public.profiles on delete cascade,
  inviter_id uuid not null references public.profiles on delete cascade,
  created_at timestamptz not null default now(),
  unique (group_id, invitee_id)
);

create table if not exists public.plays (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles on delete cascade,
  mode text not null check (mode in ('daily', 'endless')),
  play_date date not null default ((now() at time zone 'Europe/London')::date),
  attempt smallint,
  score int not null default 0 check (score between 0 and 1000000),
  words int not null default 0,
  level int not null default 1,
  longest text,
  finished boolean not null default false,
  meta jsonb,
  flagged boolean not null default false,
  created_at timestamptz not null default now()
);
alter table public.plays add column if not exists meta jsonb;
alter table public.plays add column if not exists flagged boolean not null default false;
create index if not exists plays_user_date on public.plays (user_id, play_date);

alter table public.profiles enable row level security;
alter table public.groups enable row level security;
alter table public.group_members enable row level security;
alter table public.group_invites enable row level security;
alter table public.plays enable row level security;

drop policy if exists "read own profile" on public.profiles;
create policy "read own profile" on public.profiles for select using (id = auth.uid());

-- ---------- Helpers ----------
-- The daily game resets at midnight UK time.
create or replace function public.plonkle_today() returns date
language sql stable set search_path = public as $$ select (now() at time zone 'Europe/London')::date $$;

create or replace function public.is_member(p_group uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from group_members where group_id = p_group and user_id = auth.uid())
$$;

create or replace function public.require_profile() returns void
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  if not exists (select 1 from profiles where id = auth.uid()) then
    raise exception 'Set up your profile first';
  end if;
end $$;

-- ---------- Profile ----------
create or replace function public.username_available(p_username text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select lower(p_username) ~ '^[a-z0-9_]{3,20}$'
     and not exists (select 1 from profiles where username = lower(p_username)::citext and id is distinct from auth.uid())
$$;

create or replace function public.save_profile(p_username text, p_display_name text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  p_username := lower(trim(both '@ ' from p_username));
  p_display_name := trim(p_display_name);
  if p_username !~ '^[a-z0-9_]{3,20}$' then
    raise exception 'Usernames are 3 to 20 letters, numbers or underscores';
  end if;
  if char_length(p_display_name) not between 1 and 40 then
    raise exception 'Please enter your name';
  end if;
  if exists (select 1 from profiles where username = p_username::citext and id <> auth.uid()) then
    raise exception 'That username is taken';
  end if;
  insert into profiles (id, username, display_name) values (auth.uid(), p_username, p_display_name)
  on conflict (id) do update set username = excluded.username, display_name = excluded.display_name;
exception when unique_violation then
  raise exception 'That username is taken';
end $$;

-- One call for the home screen: profile, today's attempts, bests, pending invites.
create or replace function public.home() returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare r json;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  select json_build_object(
    'profile', (select json_build_object('username', username::text, 'display_name', display_name) from profiles where id = auth.uid()),
    'daily_used', (select count(*) from plays where user_id = auth.uid() and mode = 'daily' and play_date = plonkle_today()),
    'daily_best', (select coalesce(max(score), 0) from plays where user_id = auth.uid() and mode = 'daily' and play_date = plonkle_today()),
    'best', (select coalesce(max(score), 0) from plays where user_id = auth.uid()),
    'played', (select count(*) from plays where user_id = auth.uid()),
    'invites', (select count(*) from group_invites where invitee_id = auth.uid())
  ) into r;
  return r;
end $$;

-- ---------- Groups ----------
create or replace function public.create_group(p_name text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare gid uuid;
begin
  perform require_profile();
  p_name := trim(p_name);
  if char_length(p_name) not between 1 and 40 then raise exception 'Group names are 1 to 40 characters'; end if;
  if (select count(*) from group_members where user_id = auth.uid()) >= 20 then
    raise exception 'You can be in up to 20 groups';
  end if;
  insert into groups (name, owner_id) values (p_name, auth.uid()) returning id into gid;
  insert into group_members (group_id, user_id) values (gid, auth.uid());
  return gid;
end $$;

create or replace function public.my_groups() returns table (id uuid, name text, invite_code text, is_owner boolean, members int)
language sql stable security definer set search_path = public, extensions as $$
  select g.id, g.name, g.invite_code, g.owner_id = auth.uid(),
         (select count(*)::int from group_members m2 where m2.group_id = g.id)
  from groups g
  join group_members m on m.group_id = g.id and m.user_id = auth.uid()
  order by g.created_at
$$;

create or replace function public.rename_group(p_group uuid, p_name text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  p_name := trim(p_name);
  if char_length(p_name) not between 1 and 40 then raise exception 'Group names are 1 to 40 characters'; end if;
  update groups set name = p_name where id = p_group and owner_id = auth.uid();
  if not found then raise exception 'Only the group owner can rename it'; end if;
end $$;

create or replace function public.invite_user(p_group uuid, p_username text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare uid uuid;
begin
  perform require_profile();
  if not is_member(p_group) then raise exception 'You are not in this group'; end if;
  p_username := lower(trim(both '@ ' from p_username));
  select id into uid from profiles where username = p_username::citext;
  if uid is null then raise exception 'No player called @%', p_username; end if;
  if exists (select 1 from group_members where group_id = p_group and user_id = uid) then
    raise exception '@% is already in this group', p_username;
  end if;
  if (select count(*) from group_members where group_id = p_group) >= 50 then
    raise exception 'Groups can have up to 50 players';
  end if;
  insert into group_invites (group_id, invitee_id, inviter_id) values (p_group, uid, auth.uid())
  on conflict (group_id, invitee_id) do nothing;
end $$;

create or replace function public.my_invites() returns table (id uuid, group_name text, inviter text)
language sql stable security definer set search_path = public, extensions as $$
  select i.id, g.name, p.username::text
  from group_invites i
  join groups g on g.id = i.group_id
  join profiles p on p.id = i.inviter_id
  where i.invitee_id = auth.uid()
  order by i.created_at desc
$$;

create or replace function public.respond_invite(p_invite uuid, p_accept boolean) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare gid uuid;
begin
  delete from group_invites where id = p_invite and invitee_id = auth.uid() returning group_id into gid;
  if gid is null then raise exception 'That invite has gone'; end if;
  if p_accept then
    insert into group_members (group_id, user_id) values (gid, auth.uid()) on conflict do nothing;
  end if;
  return gid;
end $$;

-- Anyone with a group's invite link can join it.
create or replace function public.join_by_code(p_code text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare gid uuid;
begin
  perform require_profile();
  select id into gid from groups where invite_code = p_code;
  if gid is null then raise exception 'That invite link is not valid'; end if;
  if (select count(*) from group_members where group_id = gid) >= 50 then
    raise exception 'That group is full';
  end if;
  insert into group_members (group_id, user_id) values (gid, auth.uid()) on conflict do nothing;
  delete from group_invites where group_id = gid and invitee_id = auth.uid();
  return gid;
end $$;

create or replace function public.leave_group(p_group uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare nxt uuid;
begin
  delete from group_members where group_id = p_group and user_id = auth.uid();
  if exists (select 1 from groups where id = p_group and owner_id = auth.uid()) then
    select user_id into nxt from group_members where group_id = p_group order by joined_at limit 1;
    if nxt is null then
      delete from groups where id = p_group;
    else
      update groups set owner_id = nxt where id = p_group;
    end if;
  end if;
end $$;

create or replace function public.remove_member(p_group uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from groups where id = p_group and owner_id = auth.uid()) then
    raise exception 'Only the group owner can remove players';
  end if;
  if p_user = auth.uid() then raise exception 'Use Leave group instead'; end if;
  delete from group_members where group_id = p_group and user_id = p_user;
end $$;

create or replace function public.delete_group(p_group uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  delete from groups where id = p_group and owner_id = auth.uid();
  if not found then raise exception 'Only the group owner can delete it'; end if;
end $$;

-- Leaderboard: everyone in the group with today's best, attempts used, and all-time best.
drop function if exists public.group_board(uuid);
create function public.group_board(p_group uuid)
returns table (user_id uuid, username text, display_name text, today_best int, today_attempts int, all_time int, is_me boolean, is_owner boolean, games int)
language plpgsql stable security definer set search_path = public, extensions as $$
#variable_conflict use_column
begin
  if not is_member(p_group) then raise exception 'You are not in this group'; end if;
  return query
  select p.id, p.username::text, p.display_name,
    (select max(x.score) from plays x where x.user_id = p.id and x.mode = 'daily' and x.play_date = plonkle_today() and not x.flagged)::int,
    (select count(*) from plays x where x.user_id = p.id and x.mode = 'daily' and x.play_date = plonkle_today())::int,
    (select coalesce(max(x.score), 0) from plays x where x.user_id = p.id and not x.flagged)::int,
    p.id = auth.uid(),
    p.id = (select g.owner_id from groups g where g.id = p_group),
    (select count(*) from plays x where x.user_id = p.id)::int
  from group_members m
  join profiles p on p.id = m.user_id
  where m.group_id = p_group;
end $$;

-- ---------- Plays ----------
-- Starting a daily game uses one of the 3 attempts, even if it is abandoned.
create or replace function public.start_play(p_mode text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare n int; pid uuid;
begin
  perform require_profile();
  perform pg_advisory_xact_lock(hashtext(auth.uid()::text));
  if p_mode = 'daily' then
    select count(*) into n from plays where user_id = auth.uid() and mode = 'daily' and play_date = plonkle_today();
    if n >= 3 then raise exception 'No daily attempts left today. New game at midnight.'; end if;
    insert into plays (user_id, mode, attempt, play_date) values (auth.uid(), 'daily', n + 1, plonkle_today()) returning id into pid;
  elsif p_mode = 'endless' then
    insert into plays (user_id, mode, play_date) values (auth.uid(), 'endless', plonkle_today()) returning id into pid;
  else
    raise exception 'Unknown mode';
  end if;
  return pid;
end $$;

-- Called as the score grows and once at the end (p_final = true).
drop function if exists public.update_play(uuid, int, int, int, text, boolean);
create or replace function public.update_play(p_id uuid, p_score int, p_words int, p_level int, p_longest text, p_final boolean, p_meta jsonb default null)
returns void
language plpgsql security definer set search_path = public, extensions as $$
declare m int; t int; d int; man int; lim numeric; pz numeric; slow boolean := false;
begin
  m := coalesce((p_meta->>'mouse')::int, 0);
  t := coalesce((p_meta->>'teleport')::int, 0);
  d := coalesce((p_meta->>'drops')::int, 0);
  man := coalesce((p_meta->>'manual')::int, 0);
  lim := coalesce((p_meta->>'limit')::numeric, d * 9000) / 1000.0;
  pz := least(coalesce((p_meta->>'paused')::numeric, 0), 1800000) / 1000.0;
  -- Real time taken (server clock) can't be longer than the game's timers allow, unless the timer was tampered with.
  if p_final and d >= 10 then
    select extract(epoch from now() - created_at) > lim + d * 1.5 + pz + 30 into slow from plays where id = p_id;
  end if;
  update plays set
    score = least(greatest(p_score, 0), 1000000), words = greatest(p_words, 0), level = greatest(p_level, 1),
    longest = left(p_longest, 12), finished = p_final, meta = coalesce(p_meta, meta),
    -- Flag automated play: frozen timer, automation browser, synthetic clicks, or a mouse that jumps straight onto targets.
    flagged = flagged or coalesce(slow, false) or coalesce((p_meta->>'wd')::boolean, false)
      or coalesce((p_meta->>'untrusted')::int, 0) > 0 or (m >= 10 and t >= 0.8 * m)
      -- Inhumanly fast: auto-clickers and scripts drop letters faster than anyone can read them.
      or (man >= 20 and coalesce((p_meta->>'med')::int, 9999) < 300)
      or coalesce((p_meta->>'fast')::int, 0) >= 15
  where id = p_id and user_id = auth.uid() and not finished and created_at > now() - interval '6 hours';
end $$;

-- ---------- Permissions ----------
revoke execute on function public.plonkle_today, public.is_member, public.require_profile,
  public.username_available, public.save_profile, public.home, public.create_group, public.my_groups,
  public.rename_group, public.invite_user, public.my_invites, public.respond_invite, public.join_by_code,
  public.leave_group, public.remove_member, public.delete_group, public.group_board,
  public.start_play, public.update_play(uuid, int, int, int, text, boolean, jsonb)
  from public, anon;
grant execute on function public.plonkle_today, public.is_member, public.require_profile,
  public.username_available, public.save_profile, public.home, public.create_group, public.my_groups,
  public.rename_group, public.invite_user, public.my_invites, public.respond_invite, public.join_by_code,
  public.leave_group, public.remove_member, public.delete_group, public.group_board,
  public.start_play, public.update_play(uuid, int, int, int, text, boolean, jsonb)
  to authenticated;

-- Internal helpers are only used inside the functions above.
revoke execute on function public.is_member(uuid), public.require_profile(), public.plonkle_today() from authenticated, anon, public;

-- Public leaderboard: every player, top 50 plus your own row.
drop function if exists public.global_board(text);
create function public.global_board(p_tab text)
returns table (user_id uuid, username text, display_name text, today_best int, today_attempts int, all_time int, is_me boolean, is_owner boolean, rank int, games int)
language plpgsql stable security definer set search_path = public, extensions as $$
#variable_conflict use_column
begin
  perform require_profile();
  return query
  with s as (
    select p.id as uid, p.username::text as uname, p.display_name as dname,
      (select max(x.score) from plays x where x.user_id = p.id and x.mode = 'daily' and x.play_date = plonkle_today() and not x.flagged)::int as tb,
      (select count(*) from plays x where x.user_id = p.id and x.mode = 'daily' and x.play_date = plonkle_today())::int as ta,
      (select coalesce(max(x.score), 0) from plays x where x.user_id = p.id and not x.flagged)::int as atb,
      (select count(*) from plays x where x.user_id = p.id)::int as gm
    from profiles p
  ), r as (
    select s.*, (rank() over (order by case when p_tab = 'all' then s.atb else coalesce(s.tb, -1) end desc))::int as rk from s
  )
  select r.uid, r.uname, r.dname, r.tb, r.ta, r.atb, r.uid = auth.uid(), false, r.rk, r.gm
  from r
  where (r.rk <= 50 and ((p_tab = 'all' and r.atb > 0) or (p_tab <> 'all' and r.tb is not null))) or r.uid = auth.uid()
  order by r.rk, r.dname;
end $$;
revoke execute on function public.global_board(text) from public, anon;
grant execute on function public.global_board(text) to authenticated;


-- Admin view: admins can list every group and open any group's leaderboard. Add admins with:
--   insert into public.admins select id from public.profiles where username = 'gbj';
create table if not exists public.admins (user_id uuid primary key references auth.users on delete cascade);
alter table public.admins enable row level security;
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from admins where user_id = auth.uid())
$$;
revoke execute on function public.is_admin() from public, anon, authenticated;
create or replace function public.admin_groups()
returns table (id uuid, name text, owner text, members int, created_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions as $$
#variable_conflict use_column
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  return query
  select g.id, g.name, p.username::text, (select count(*)::int from group_members m where m.group_id = g.id), g.created_at
  from groups g join profiles p on p.id = g.owner_id order by g.created_at desc;
end $$;
revoke execute on function public.admin_groups() from public, anon;
grant execute on function public.admin_groups() to authenticated;
-- Note: group_board and home() in the live database also allow/report admin (migration admin_view).
