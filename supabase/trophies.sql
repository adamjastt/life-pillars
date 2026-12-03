-- Life Pillars: the trophy cabinet at Grandma's. Club records, the biggest fish, challenge cups and pond champions.
-- Run clans.sql first. Safe to run more than once.
create or replace function public.clan_trophies() returns json language sql stable security definer set search_path = public as $$
  with c as (select public.my_clan() id),
  cat as (
    select m.user_id, x->>'species' sp, nullif(x->>'g', '')::numeric g, x->>'date' d
    from c join public.clan_members m on m.clan_id = c.id and m.status = 'joined'
    join public.pillars_data p on p.user_id = m.user_id
    cross join lateral jsonb_array_elements(case when jsonb_typeof(p.data->'fish'->'catches') = 'array' then p.data->'fish'->'catches' else '[]'::jsonb end) x
    where coalesce(x->>'date', '') ~ '^\d{4}-\d{2}-\d{2}$' and coalesce(x->>'species', '') <> ''
      and coalesce(x->>'g', '') ~ '^\d+(\.\d+)?$' and (x->>'g')::numeric > 0
      and (x->>'date')::date >= m.joined_at::date and (x->>'date')::date <= current_date + 1),
  rec as (select distinct on (lower(sp)) sp, g, user_id, d from cat order by lower(sp), g desc, d)
  select case when (select id from c) is null then null else json_build_object(
    'records', (select coalesce(json_agg(json_build_object('species', sp, 'g', round(g), 'user_id', user_id, 'date', d) order by g desc), '[]'::json) from (select * from rec order by g desc limit 40) r),
    'top', (select coalesce(json_agg(json_build_object('species', sp, 'g', round(g), 'user_id', user_id, 'date', d) order by g desc, d), '[]'::json) from (select * from cat order by g desc, d limit 3) t),
    'pond', (select coalesce(json_agg(json_build_object('species', f.species, 'g', round(public.fish_grams(f)), 'user_id', f.user_id, 'date', to_char(f.promoted_at at time zone 'UTC', 'YYYY-MM-DD')) order by public.fish_grams(f) desc), '[]'::json)
             from (select * from public.clan_fish where clan_id = (select id from c) and place = 'pond' order by promoted_at limit 200) f),
    'wins', (select coalesce(json_agg(json_build_object('kind', w.kind, 'week', w.week, 'xp', w.xp) order by w.week desc), '[]'::json) from public.clan_wins w where w.clan_id = (select id from c))
  ) end
$$;
revoke all on function public.clan_trophies() from public;
grant execute on function public.clan_trophies() to authenticated;
