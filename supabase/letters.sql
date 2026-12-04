-- One-off letters that wash up as a special message in a bottle on The Bank. Safe to run more than once.
create table if not exists public.bottle_letters(
  id uuid primary key default gen_random_uuid(),
  to_user uuid not null references auth.users(id) on delete cascade,
  title text,
  body text not null check (char_length(body) <= 2000),
  sign text,
  kind text not null default 'letter',
  created_at timestamptz not null default now(),
  opened_at timestamptz
);
alter table public.bottle_letters enable row level security;
drop policy if exists letters_read on public.bottle_letters;
create policy letters_read on public.bottle_letters for select to authenticated using (to_user = auth.uid());
grant select on public.bottle_letters to authenticated;
grant all on public.bottle_letters to service_role;

-- the reader marks it opened so the bottle stops washing up
create or replace function public.letter_read(l uuid) returns boolean language plpgsql security definer set search_path = public as $$
begin
  update public.bottle_letters set opened_at = now() where id = l and to_user = auth.uid() and opened_at is null;
  return found;
end $$;
revoke all on function public.letter_read(uuid) from public;
grant execute on function public.letter_read(uuid) to authenticated;
