-- BYOND Roadmap: plak dit hele bestand in Supabase > SQL Editor en klik op Run.
-- Onderaan verschijnt jouw persoonlijke coachcode.

create table public.invites (
  code text primary key default upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)),
  name text not null check (char_length(name) between 1 and 80),
  role text not null default 'student' check (role in ('student','coach')),
  created_at timestamptz not null default now(),
  used_at timestamptz
);
create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  name text not null,
  role text not null check (role in ('student','coach')),
  created_at timestamptz not null default now()
);
create table public.progress (
  student_id uuid not null references public.profiles on delete cascade,
  item_id text not null check (char_length(item_id) <= 40),
  done_at timestamptz not null default now(),
  primary key (student_id, item_id)
);
create table public.notes (
  student_id uuid not null references public.profiles on delete cascade,
  stage_id text not null check (char_length(stage_id) <= 40),
  body text not null default '' check (char_length(body) <= 20000),
  updated_at timestamptz not null default now(),
  primary key (student_id, stage_id)
);
create table public.messages (
  id bigint generated always as identity primary key,
  student_id uuid not null references public.profiles on delete cascade,
  from_coach boolean not null,
  stage_id text check (char_length(stage_id) <= 40),
  body text not null check (char_length(body) between 1 and 4000),
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index on public.messages (student_id, created_at);

create function public.is_coach() returns boolean
language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.profiles where id = auth.uid() and role = 'coach') $$;

-- Een account aanmaken kan alleen met een ongebruikte code; de code bepaalt naam en rol.
create function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
declare inv public.invites;
begin
  update public.invites set used_at = now()
   where code = upper(trim(new.raw_user_meta_data->>'code')) and used_at is null
   returning * into inv;
  if inv.code is null then raise exception 'ongeldige uitnodigingscode'; end if;
  insert into public.profiles (id, name, role) values (new.id, inv.name, inv.role);
  return new;
end $$;
create trigger byond_new_user after insert on auth.users
  for each row execute function public.handle_new_user();

create function public.mark_read(sid uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.is_coach() then
    update public.messages set read_at = now() where student_id = sid and not from_coach and read_at is null;
  elsif sid = auth.uid() then
    update public.messages set read_at = now() where student_id = sid and from_coach and read_at is null;
  end if;
end $$;

-- Wie mag wat zien: een student alleen zichzelf, een coach iedereen.
alter table public.invites  enable row level security;
alter table public.profiles enable row level security;
alter table public.progress enable row level security;
alter table public.notes    enable row level security;
alter table public.messages enable row level security;

create policy "coach leest codes"   on public.invites for select to authenticated using (public.is_coach());
create policy "coach nodigt uit"    on public.invites for insert to authenticated with check (public.is_coach() and role = 'student');
create policy "coach trekt in"      on public.invites for delete to authenticated using (public.is_coach() and used_at is null);
create policy "profiel lezen"       on public.profiles for select to authenticated using (id = auth.uid() or public.is_coach());
create policy "voortgang"           on public.progress for all to authenticated
  using (student_id = auth.uid() or public.is_coach()) with check (student_id = auth.uid() or public.is_coach());
create policy "notities lezen"      on public.notes for select to authenticated using (student_id = auth.uid() or public.is_coach());
create policy "notities maken"      on public.notes for insert to authenticated with check (student_id = auth.uid());
create policy "notities wijzigen"   on public.notes for update to authenticated using (student_id = auth.uid()) with check (student_id = auth.uid());
create policy "berichten lezen"     on public.messages for select to authenticated using (student_id = auth.uid() or public.is_coach());
create policy "berichten sturen"    on public.messages for insert to authenticated
  with check (from_coach = public.is_coach() and (student_id = auth.uid() or public.is_coach()));

revoke all on public.invites, public.profiles, public.progress, public.notes, public.messages from anon, authenticated;
grant select on public.profiles to authenticated;
grant select, delete on public.invites to authenticated;
grant insert (name) on public.invites to authenticated;
grant select, insert, update, delete on public.progress to authenticated;
grant select, insert, update on public.notes to authenticated;
grant select on public.messages to authenticated;
grant insert (student_id, from_coach, stage_id, body) on public.messages to authenticated;
revoke execute on function public.mark_read(uuid), public.is_coach(), public.handle_new_user() from public, anon;
grant execute on function public.mark_read(uuid), public.is_coach() to authenticated;

-- Pas 'Coach' aan naar je eigen naam. Voor elke extra coach voer je alleen deze regel opnieuw uit.
insert into public.invites (name, role) values ('Coach', 'coach') returning code as jouw_coachcode;
