-- Life Pillars: the admin page. Only people listed in public.admins can use any of these.
-- Run after scales.sql, shop.sql and clans.sql. Safe to run more than once.
create table if not exists public.admins(user_id uuid primary key references auth.users(id) on delete cascade, added_at timestamptz not null default now());
alter table public.admins enable row level security;
revoke all on public.admins from anon, authenticated;
grant all on public.admins to service_role;

create or replace function public.is_admin() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid())
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated;

create or replace function public.admin_check() returns void language plpgsql stable security definer set search_path = public as $$
begin if not public.is_admin() then raise exception 'not allowed'; end if; end $$;
revoke all on function public.admin_check() from public;

create or replace function public.admin_catches(d jsonb) returns integer language sql immutable as $$
  select case when jsonb_typeof(d->'fish'->'catches') = 'array' then jsonb_array_length(d->'fish'->'catches') else 0 end
$$;

-- the headline numbers
create or replace function public.admin_overview() returns json language plpgsql stable security definer set search_path = public as $$
begin
  perform public.admin_check();
  return json_build_object(
    'users', (select count(*) from auth.users),
    'new_7d', (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'active_7d', (select count(*) from public.pillars_data where updated_at > now() - interval '7 days'),
    'active_1d', (select count(*) from public.pillars_data where updated_at > now() - interval '1 day'),
    'catches', (select coalesce(sum(public.admin_catches(data)), 0) from public.pillars_data),
    'clubs', (select count(*) from public.clans),
    'scales_held', (select coalesce(sum(balance), 0) from public.wallets),
    'scales_earned', (select coalesce(sum(amount), 0) from public.scale_log where amount > 0 and not revoked),
    'scales_spent', (select coalesce(-sum(amount), 0) from public.scale_log where reason = 'shop'),
    'purchases', (select count(*) from public.owned_items),
    'items', (select coalesce(json_agg(json_build_object('item', item, 'n', n) order by n desc), '[]'::json) from (select item, count(*) n from public.owned_items group by item) x)
  );
end $$;

-- everyone, most recently active first (optionally filtered by name, code or email)
create or replace function public.admin_users(q text default '') returns json language plpgsql stable security definer set search_path = public as $$
declare t text := lower(btrim(coalesce(q, '')));
begin
  perform public.admin_check();
  return (select coalesce(json_agg(r order by r.last_active desc nulls last), '[]'::json) from (
    select u.id user_id, p.name, p.code, u.email, u.created_at joined, d.updated_at last_active,
      coalesce(w.balance, 0) balance, public.admin_catches(d.data) catches,
      (select k.name from public.clan_members m join public.clans k on k.id = m.clan_id where m.user_id = u.id and m.status = 'joined' limit 1) club,
      (select count(*) from public.owned_items o where o.user_id = u.id) owned,
      exists (select 1 from public.admins a where a.user_id = u.id) is_admin
    from auth.users u left join public.profiles p on p.user_id = u.id left join public.pillars_data d on d.user_id = u.id left join public.wallets w on w.user_id = u.id
    where t = '' or lower(coalesce(p.name, '')) like '%' || t || '%' or lower(coalesce(p.code, '')) like '%' || t || '%' or lower(coalesce(u.email, '')) like '%' || t || '%'
    order by d.updated_at desc nulls last limit 300) r);
end $$;

-- one person in detail
create or replace function public.admin_user(u uuid) returns json language plpgsql stable security definer set search_path = public as $$
begin
  perform public.admin_check();
  return json_build_object(
    'balance', coalesce((select balance from public.wallets where user_id = u), 0),
    'log', (select coalesce(json_agg(l order by l.created_at desc), '[]'::json) from (select amount, reason, label, revoked, created_at from public.scale_log where user_id = u order by created_at desc limit 40) l),
    'owned', (select coalesce(json_agg(json_build_object('item', item, 'at', bought_at) order by bought_at desc), '[]'::json) from public.owned_items where user_id = u)
  );
end $$;

-- give (or take back) Scales. Shows up in their pocket with your note.
create or replace function public.admin_give(u uuid, amount integer, note text) returns integer language plpgsql security definer set search_path = public as $$
declare bal integer; n text := btrim(coalesce(note, ''));
begin
  perform public.admin_check();
  if amount is null or amount = 0 or amount < -5000 or amount > 5000 then raise exception 'amount must be between -5000 and 5000'; end if;
  if n = '' then n := case when amount > 0 then 'A gift from The Bank' else 'Adjustment' end; end if;
  if not exists (select 1 from auth.users where id = u) then raise exception 'no such user'; end if;
  insert into public.wallets(user_id, balance) values (u, 0) on conflict (user_id) do nothing;
  select balance into bal from public.wallets where user_id = u for update;
  if bal + amount < 0 then raise exception 'they only have % Scales', bal; end if;
  update public.wallets set balance = balance + amount, updated_at = now() where user_id = u returning balance into bal;
  insert into public.scale_log(user_id, amount, reason, ref, label) values (u, amount, 'admin', gen_random_uuid()::text, left(n, 80));
  return bal;
end $$;

-- recent purchases across everyone
create or replace function public.admin_purchases() returns json language plpgsql stable security definer set search_path = public as $$
begin
  perform public.admin_check();
  return (select coalesce(json_agg(r order by r.created_at desc), '[]'::json) from (
    select l.user_id, p.name, l.ref item, -l.amount price, l.created_at from public.scale_log l left join public.profiles p on p.user_id = l.user_id
    where l.reason = 'shop' order by l.created_at desc limit 150) r);
end $$;

-- every club with its size, head and XP
create or replace function public.admin_clubs() returns json language plpgsql stable security definer set search_path = public as $$
begin
  perform public.admin_check();
  return (select coalesce(json_agg(r order by r.xp desc), '[]'::json) from (
    select k.id, k.name, k.created_at, p.name head, (select count(*) from public.clan_members m where m.clan_id = k.id and m.status = 'joined') members,
      public.clan_xp(k.id) xp from public.clans k left join public.profiles p on p.user_id = k.owner) r);
end $$;

revoke all on function public.admin_overview(), public.admin_users(text), public.admin_user(uuid), public.admin_give(uuid, integer, text), public.admin_purchases(), public.admin_clubs() from public;
grant execute on function public.admin_overview(), public.admin_users(text), public.admin_user(uuid), public.admin_give(uuid, integer, text), public.admin_purchases(), public.admin_clubs() to authenticated;
