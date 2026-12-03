-- Life Pillars: the notice board on Grandma's wall. Club members pin short notes, others can say "I'm in".
-- Run clans.sql first. Safe to run more than once.
create table if not exists public.clan_notes(
  id uuid primary key default gen_random_uuid(),
  clan_id uuid not null references public.clans(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 140),
  created_at timestamptz not null default now(),
  pushed_at timestamptz
);
create index if not exists clan_notes_clan on public.clan_notes(clan_id, created_at desc);
create table if not exists public.clan_note_ins(
  note_id uuid not null references public.clan_notes(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  primary key (note_id, user_id)
);
alter table public.clan_notes enable row level security;
alter table public.clan_note_ins enable row level security;
-- no direct table access from the app: everything goes through the functions below
revoke all on public.clan_notes from anon, authenticated;
revoke all on public.clan_note_ins from anon, authenticated;
grant all on public.clan_notes to service_role;
grant all on public.clan_note_ins to service_role;

-- the last three weeks of notes for your club, newest first
create or replace function public.clan_notes() returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(n order by n.created_at desc), '[]'::json) from (
    select x.id, x.user_id, x.body, x.created_at,
      coalesce((select json_agg(i.user_id) from public.clan_note_ins i where i.note_id = x.id), '[]'::json) as ins
    from public.clan_notes x
    where x.clan_id = public.my_clan() and x.created_at > now() - interval '21 days'
    order by x.created_at desc limit 30
  ) n
$$;

-- pin a note (up to 5 a day each)
create or replace function public.clan_note_add(b text) returns uuid language plpgsql security definer set search_path = public as $$
declare c uuid := public.my_clan(); t text := btrim(coalesce(b, '')); nid uuid;
begin
  if c is null then raise exception 'not in a club'; end if;
  if t = '' then raise exception 'empty note'; end if;
  if char_length(t) > 140 then raise exception 'note too long'; end if;
  if (select count(*) from public.clan_notes where user_id = auth.uid() and created_at > now() - interval '1 day') >= 5 then
    raise exception 'too many notes today';
  end if;
  insert into public.clan_notes(clan_id, user_id, body) values (c, auth.uid(), t) returning id into nid;
  return nid;
end $$;

-- take a note down: your own, or any note if you're head of the club
create or replace function public.clan_note_del(n uuid) returns boolean language plpgsql security definer set search_path = public as $$
declare c uuid := public.my_clan();
begin
  delete from public.clan_notes x where x.id = n and x.clan_id = c
    and (x.user_id = auth.uid() or exists (select 1 from public.clans k where k.id = c and k.owner = auth.uid()));
  return found;
end $$;

-- "I'm in" on a note, tap again to take it back. Returns true if you're now in.
create or replace function public.clan_note_in(n uuid) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.clan_notes where id = n and clan_id = public.my_clan()) then raise exception 'no such note'; end if;
  delete from public.clan_note_ins where note_id = n and user_id = auth.uid();
  if found then return false; end if;
  insert into public.clan_note_ins(note_id, user_id) values (n, auth.uid());
  return true;
end $$;

revoke all on function public.clan_notes() from public;
revoke all on function public.clan_note_add(text) from public;
revoke all on function public.clan_note_del(uuid) from public;
revoke all on function public.clan_note_in(uuid) from public;
grant execute on function public.clan_notes() to authenticated;
grant execute on function public.clan_note_add(text) to authenticated;
grant execute on function public.clan_note_del(uuid) to authenticated;
grant execute on function public.clan_note_in(uuid) to authenticated;
