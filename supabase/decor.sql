-- Grandma's cottage decor: each club picks its own wallpaper, floor, rug, curtains, armchair, lamp and trim.
-- The head of the club decides, and can let other members decorate too. Some options are free, the rest
-- are bought once with scales by whoever buys them, and then belong to the whole club. Safe to run more than once.

alter table public.clans add column if not exists decor jsonb not null default '{}'::jsonb;
alter table public.clan_members add column if not exists decorator boolean not null default false;

create table if not exists public.clan_decor(
  clan_id uuid not null references public.clans(id) on delete cascade,
  item text not null,
  bought_by uuid references auth.users(id) on delete set null,
  bought_at timestamptz not null default now(),
  primary key (clan_id, item)
);
alter table public.clan_decor enable row level security;
drop policy if exists clandecor_read on public.clan_decor;
create policy clandecor_read on public.clan_decor for select to authenticated using (clan_id = public.my_clan());
grant select on public.clan_decor to authenticated;
grant all on public.clan_decor to service_role;

-- the price list (0 = free). Keep in step with DECOR in index.html.
create or replace function public.decor_item(item text) returns table(slot text, price integer, label text) language sql immutable as $$
  select v.slot, v.price, v.label from (values
    ('wall_cream','wall',0,'Cream sprig wallpaper'),('wall_sage','wall',0,'Sage stripe wallpaper'),('wall_rose','wall',40,'Rose damask wallpaper'),
    ('wall_willow','wall',60,'Willow leaf wallpaper'),('wall_tartan','wall',80,'Highland tartan wallpaper'),('wall_stars','wall',100,'Midnight stars wallpaper'),
    ('floor_oak','floor',0,'Oak boards'),('floor_walnut','floor',0,'Walnut boards'),('floor_flag','floor',40,'Flagstone floor'),
    ('floor_check','floor',60,'Chequered tiles'),('floor_herring','floor',80,'Herringbone parquet'),
    ('rug_red','rug',0,'Red oval rug'),('rug_blue','rug',0,'Blue oval rug'),('rug_rag','rug',30,'Rag rug'),
    ('rug_persian','rug',70,'Persian rug'),('rug_fish','rug',90,'Fish rug'),
    ('cur_red','curtains',0,'Red curtains'),('cur_green','curtains',0,'Green curtains'),('cur_gingham','curtains',30,'Gingham curtains'),
    ('cur_floral','curtains',50,'Floral curtains'),('cur_velvet','curtains',80,'Velvet curtains'),
    ('chair_red','chair',0,'Red armchair'),('chair_mustard','chair',0,'Mustard armchair'),('chair_floral','chair',50,'Floral armchair'),
    ('chair_tartan','chair',60,'Tartan armchair'),('chair_leather','chair',80,'Leather armchair'),
    ('lamp_cream','lamp',0,'Cream lampshade'),('lamp_pleat','lamp',0,'Pleated green lampshade'),('lamp_fringe','lamp',40,'Fringed rose lampshade'),
    ('lamp_brass','lamp',60,'Brass dome lamp'),('lamp_tiffany','lamp',90,'Stained-glass lampshade'),
    ('trim_oak','trim',0,'Dark oak trim'),('trim_white','trim',0,'Painted white trim'),('trim_sage','trim',30,'Sage green trim'),
    ('trim_navy','trim',50,'Navy trim'),('trim_gilt','trim',90,'Gilded trim'),
    ('keep_cab','keep',0,'Her earrings, kept in the trophy cabinet'),('keep_wear','keep',0,'Her earrings, worn by Grandma')
  ) v(id, slot, price, label) where v.id = item
$$;

create or replace function public.can_decorate(c uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.clans where id = c and owner = auth.uid())
      or exists (select 1 from public.clan_members where clan_id = c and user_id = auth.uid() and status = 'joined' and decorator)
$$;

-- everything the cottage needs: what's chosen, what the club owns, who can decorate
create or replace function public.decor_state() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c uuid := public.my_clan();
begin
  if c is null then return null; end if;
  return jsonb_build_object(
    'decor', (select decor from public.clans where id = c),
    'owned', coalesce((select jsonb_agg(item) from public.clan_decor where clan_id = c), '[]'::jsonb),
    'decorators', coalesce((select jsonb_agg(user_id) from public.clan_members where clan_id = c and status = 'joined' and decorator), '[]'::jsonb),
    'can', public.can_decorate(c));
end $$;

-- put something up (free, or already bought by the club)
create or replace function public.decor_set(item text) returns jsonb language plpgsql security definer set search_path = public as $$
declare c uuid := public.my_clan(); s text; p integer;
begin
  if c is null then raise exception 'not in a club'; end if;
  if not public.can_decorate(c) then raise exception 'not allowed to decorate'; end if;
  select d.slot, d.price into s, p from public.decor_item(item) d;
  if s is null then raise exception 'no such item'; end if;
  if p > 0 and not exists (select 1 from public.clan_decor where clan_id = c and clan_decor.item = decor_set.item) then raise exception 'not bought yet'; end if;
  update public.clans set decor = decor || jsonb_build_object(s, item) where id = c;
  return public.decor_state();
end $$;

-- buy something for the club with your own scales, and put it up straight away
create or replace function public.decor_buy(item text) returns jsonb language plpgsql security definer set search_path = public as $$
declare u uuid := auth.uid(); c uuid := public.my_clan(); s text; p integer; l text; bal integer;
begin
  if c is null then raise exception 'not in a club'; end if;
  if not public.can_decorate(c) then raise exception 'not allowed to decorate'; end if;
  select d.slot, d.price, d.label into s, p, l from public.decor_item(item) d;
  if s is null then raise exception 'no such item'; end if;
  if p > 0 and not exists (select 1 from public.clan_decor where clan_id = c and clan_decor.item = decor_buy.item) then
    select balance into bal from public.wallets where user_id = u for update;
    if coalesce(bal, 0) < p then raise exception 'not enough scales'; end if;
    update public.wallets set balance = balance - p, updated_at = now() where user_id = u;
    insert into public.clan_decor(clan_id, item, bought_by) values (c, item, u);
    insert into public.scale_log(user_id, amount, reason, ref, label) values (u, -p, 'shop', 'decor:' || c || ':' || item, 'Cottage: ' || l);
  end if;
  update public.clans set decor = decor || jsonb_build_object(s, item) where id = c;
  return public.decor_state() || jsonb_build_object('balance', (select balance from public.wallets where user_id = u));
end $$;

-- the head of the club lets someone decorate, or stops them
create or replace function public.decor_allow(u uuid, yes boolean) returns jsonb language plpgsql security definer set search_path = public as $$
declare c uuid := public.my_clan();
begin
  if c is null or not exists (select 1 from public.clans where id = c and owner = auth.uid()) then raise exception 'only the head of the club can do that'; end if;
  update public.clan_members set decorator = yes where clan_id = c and user_id = u and status = 'joined';
  return public.decor_state();
end $$;

revoke all on function public.decor_state(), public.decor_set(text), public.decor_buy(text), public.decor_allow(uuid, boolean) from public;
grant execute on function public.decor_state(), public.decor_set(text), public.decor_buy(text), public.decor_allow(uuid, boolean) to authenticated;
