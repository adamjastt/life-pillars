-- Life Pillars: the Tackle Shop. Prices live here on the server, so nobody can buy things cheaper from the app.
-- Safe to run more than once.
create table if not exists public.owned_items(
  user_id uuid not null references auth.users(id) on delete cascade,
  item text not null,
  bought_at timestamptz not null default now(),
  primary key (user_id, item)
);
alter table public.owned_items enable row level security;
drop policy if exists owned_read on public.owned_items;
create policy owned_read on public.owned_items for select to authenticated using (user_id = auth.uid());
grant select on public.owned_items to authenticated;
grant all on public.owned_items to service_role;

-- what's for sale and what it costs
create or replace function public.shop_item(item text) returns table(price integer, label text) language sql stable as $$
  -- December offers (UK time, back to normal on 1 January): Christmas at The Bank 20 Scales, Christmas bauble float 10 Scales
  select case when extract(month from now() at time zone 'Europe/London') = 12 and v.id = 'scene_xmas' then 20
              when extract(month from now() at time zone 'Europe/London') = 12 and v.id = 'bob_bauble' then 10 else v.price end, v.label from (values
    ('scene_xmas', 100, 'Christmas at The Bank'),
    ('scene_autumn', 80, 'Autumn Mist'),
    ('scene_spring', 80, 'Spring Bloom'),
    ('scene_summer', 80, 'Summer Evening'),
    ('scene_storm', 120, 'Stormy Night'),
    ('scene_aurora', 150, 'Northern Lights'),
    ('scene_loch', 120, 'Misty Highland Loch'),
    ('bob_bung', 10, 'Pike bung'),
    ('bob_quill', 10, 'Peacock quill'),
    ('bob_bauble', 40, 'Christmas bauble'),
    ('bob_glow', 40, 'Night glow'),
    ('bob_duck', 100, 'Rubber duck'),
    ('bob_gold', 1000, 'Golden float'),
    ('frame_rope', 15, 'Rope frame'),
    ('frame_reeds', 25, 'Reed bed'),
    ('frame_frost', 40, 'Hard frost'),
    ('frame_koi', 50, 'Koi circle'),
    ('frame_gold', 500, 'Gilded frame')
  ) v(id, price, label) where v.id = item
$$;

-- buy something with your own Scales: checks the price, your balance and that you don't already own it
create or replace function public.buy_item(item text) returns json language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); p integer; l text; bal integer;
begin
  if u is null then raise exception 'not signed in'; end if;
  select s.price, s.label into p, l from public.shop_item(item) s;
  if p is null then raise exception 'no such item'; end if;
  if exists (select 1 from public.owned_items where user_id = u and owned_items.item = buy_item.item) then
    return json_build_object('owned', true, 'balance', coalesce((select balance from public.wallets where user_id = u), 0));
  end if;
  select balance into bal from public.wallets where user_id = u for update;
  if coalesce(bal, 0) < p then raise exception 'not enough scales'; end if;
  update public.wallets set balance = balance - p, updated_at = now() where user_id = u returning balance into bal;
  insert into public.owned_items(user_id, item) values (u, item);
  insert into public.scale_log(user_id, amount, reason, ref, label) values (u, -p, 'shop', item, 'Tackle Shop: ' || l);
  return json_build_object('owned', true, 'balance', bal);
end $$;
revoke all on function public.buy_item(text) from public;
grant execute on function public.buy_item(text) to authenticated;

-- what other people see: your profile frame and float. Only things you've actually bought stick.
alter table public.profiles add column if not exists frame text;
alter table public.profiles add column if not exists bob text;
create or replace function public.profile_cosmetics_check() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.frame is not null and not exists (select 1 from public.owned_items o where o.user_id = new.user_id and o.item = new.frame) then new.frame := null; end if;
  if new.bob is not null and not exists (select 1 from public.owned_items o where o.user_id = new.user_id and o.item = new.bob) then new.bob := null; end if;
  return new;
end $$;
drop trigger if exists profile_cosmetics on public.profiles;
create trigger profile_cosmetics before insert or update on public.profiles for each row execute function public.profile_cosmetics_check();
