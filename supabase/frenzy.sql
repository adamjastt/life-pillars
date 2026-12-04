-- Feeding frenzy: all of December (UK time) each feed adds 1 to 5 oz instead of 1 oz.
-- Odds: 1 oz 10%, 2 oz 35%, 3 oz 30%, 4 oz 15%, 5 oz 10%. Safe to run more than once.

alter table public.clan_fish add column if not exists extra_oz integer not null default 0;

-- weight = starting weight + an ounce per feed + any frenzy bonus ounces
create or replace function public.fish_grams(f public.clan_fish) returns numeric language sql stable set search_path = public as $$
  select public.fish_start(f) + (f.feeds + coalesce(f.extra_oz, 0)) * 28.35
$$;

create or replace function public.frenzy_on() returns boolean language sql stable as $$
  select extract(month from (now() at time zone 'Europe/London')) = 12
$$;

create or replace function public.feed_gain() returns integer language sql volatile as $$
  select case when not public.frenzy_on() then 1
    else (select case when r < .10 then 1 when r < .45 then 2 when r < .75 then 3 when r < .90 then 4 else 5 end from (select random() r) x) end
$$;

-- one feed; returns how many feeds, bonus ounces so far and what this feed added
create or replace function public.fish_feed2(f uuid) returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.clan_fish; g integer := public.feed_gain();
begin
  update public.clan_fish set feeds = feeds + 1, extra_oz = extra_oz + g - 1, last_fed = current_date, last_fed_by = auth.uid()
  where id = f and clan_id = public.my_clan() and place = 'tank' and (last_fed is null or last_fed < current_date)
  returning * into r;
  if r.id is null then return null; end if;
  if public.fish_grams(r) >= public.fish_target(r) then
    update public.clan_fish set place = 'pond', promoted_at = now() where id = f;
  end if;
  return jsonb_build_object('feeds', r.feeds, 'extra', r.extra_oz, 'gain', g, 'frenzy', public.frenzy_on());
end $$;

-- older app versions still call fish_feed; they get the frenzy bonus too
create or replace function public.fish_feed(f uuid) returns integer language plpgsql security definer set search_path = public as $$
declare j jsonb := public.fish_feed2(f);
begin
  return (j->>'feeds')::integer;
end $$;

grant execute on function public.fish_feed2(uuid), public.fish_feed(uuid) to authenticated;
