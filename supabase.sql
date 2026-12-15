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

create table if not exists public.approvals (
  student_id uuid not null references public.profiles on delete cascade,
  stage_id text not null check (char_length(stage_id) <= 40),
  approved_at timestamptz not null default now(),
  seen_at timestamptz,
  primary key (student_id, stage_id)
);
create table if not exists public.plans (
  student_id uuid primary key references public.profiles on delete cascade,
  calls_total int not null default 0 check (calls_total between 0 and 200)
);
create table if not exists public.appointments (
  id bigint generated always as identity primary key,
  student_id uuid not null references public.profiles on delete cascade,
  kind text not null check (kind in ('call','deadline')),
  title text not null default '' check (char_length(title) <= 120),
  starts_at timestamptz not null,
  minutes int not null default 0 check (minutes between 0 and 600),
  learned text not null default '' check (char_length(learned) <= 4000),
  done boolean not null default false
);
create index if not exists appointments_student on public.appointments (student_id, starts_at);
create table if not exists public.packages (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 1 and 80),
  price text not null default '' check (char_length(price) <= 60),
  body text not null default '' check (char_length(body) <= 2000)
);

-- Een student mag bij een eigen afspraak alleen invullen wat er geleerd is en een deadline afvinken.
create or replace function public.student_appointment(aid bigint, txt text default null, is_done boolean default null) returns void
language sql security definer set search_path = '' as $$
  update public.appointments set learned = coalesce(txt, learned),
    done = case when kind = 'deadline' then coalesce(is_done, done) else done end
  where id = aid and student_id = auth.uid();
$$;
create or replace function public.seen_approvals() returns void
language sql security definer set search_path = '' as $$
  update public.approvals set seen_at = now() where student_id = auth.uid() and seen_at is null;
$$;

alter table public.approvals    enable row level security;
alter table public.plans        enable row level security;
alter table public.appointments enable row level security;
alter table public.packages     enable row level security;

do $$ declare t text; begin
  foreach t in array array['approvals','plans','appointments'] loop
    execute format('drop policy if exists "lezen" on public.%I', t);
    execute format('drop policy if exists "coach beheert" on public.%I', t);
    execute format('create policy "lezen" on public.%I for select to authenticated using (student_id = auth.uid() or public.is_coach())', t);
    execute format('create policy "coach beheert" on public.%I for all to authenticated using (public.is_coach()) with check (public.is_coach())', t);
  end loop;
end $$;
drop policy if exists "lezen" on public.packages;
drop policy if exists "coach beheert" on public.packages;
create policy "lezen" on public.packages for select to authenticated using (exists (select 1 from public.profiles where id = auth.uid()));
create policy "coach beheert" on public.packages for all to authenticated using (public.is_coach()) with check (public.is_coach());

revoke all on public.approvals, public.plans, public.appointments, public.packages from anon, authenticated;
grant select, insert, update, delete on public.approvals, public.plans, public.appointments, public.packages to authenticated;
revoke execute on function public.student_appointment(bigint, text, boolean), public.seen_approvals() from public, anon;
grant execute on function public.student_appointment(bigint, text, boolean), public.seen_approvals() to authenticated;
notify pgrst, 'reload schema';

-- Documenten
create table if not exists public.documents (
  id uuid primary key default gen_random_uuid(),
  student_id uuid references public.profiles on delete cascade, -- leeg = template voor iedereen
  name text not null check (char_length(name) between 1 and 160),
  path text not null unique,
  size bigint not null default 0,
  created_at timestamptz not null default now(),
  seen_at timestamptz,
  check (path like coalesce(student_id::text, 'templates') || '/%')
);
create index if not exists documents_student on public.documents (student_id, created_at);
alter table public.documents enable row level security;

drop policy if exists "documenten lezen" on public.documents;
drop policy if exists "documenten toevoegen" on public.documents;
drop policy if exists "documenten bekeken" on public.documents;
drop policy if exists "documenten verwijderen" on public.documents;
create policy "documenten lezen" on public.documents for select to authenticated
  using (student_id = auth.uid() or public.is_coach() or (student_id is null and exists (select 1 from public.profiles where id = auth.uid())));
create policy "documenten toevoegen" on public.documents for insert to authenticated
  with check (student_id = auth.uid() or (student_id is null and public.is_coach()));
create policy "documenten bekeken" on public.documents for update to authenticated using (public.is_coach()) with check (public.is_coach());
create policy "documenten verwijderen" on public.documents for delete to authenticated
  using (public.is_coach() or (student_id = auth.uid() and seen_at is null));

revoke all on public.documents from anon, authenticated;
grant select, delete on public.documents to authenticated;
grant insert (student_id, name, path, size) on public.documents to authenticated;
grant update (seen_at) on public.documents to authenticated;

-- Afgeschermde opslag: maximaal 20 MB per bestand, alleen Excel, Word, PDF, CSV en afbeeldingen.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('documenten', 'documenten', false, 20971520, array[
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet','application/vnd.ms-excel','text/csv',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/msword',
  'application/pdf','image/png','image/jpeg','image/webp'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "byond bestanden lezen" on storage.objects;
drop policy if exists "byond bestanden toevoegen" on storage.objects;
drop policy if exists "byond bestanden verwijderen" on storage.objects;
create policy "byond bestanden lezen" on storage.objects for select to authenticated
  using (bucket_id = 'documenten' and (public.is_coach() or split_part(name, '/', 1) = auth.uid()::text
    or (split_part(name, '/', 1) = 'templates' and exists (select 1 from public.profiles p where p.id = auth.uid()))));
create policy "byond bestanden toevoegen" on storage.objects for insert to authenticated
  with check (bucket_id = 'documenten' and ((split_part(name, '/', 1) = 'templates' and public.is_coach())
    or (split_part(name, '/', 1) = auth.uid()::text and exists (select 1 from public.profiles p where p.id = auth.uid()))));
create policy "byond bestanden verwijderen" on storage.objects for delete to authenticated
  using (bucket_id = 'documenten' and (public.is_coach() or (split_part(name, '/', 1) = auth.uid()::text
    and not exists (select 1 from public.documents d where d.path = objects.name and d.seen_at is not null))));
notify pgrst, 'reload schema';

-- Pas 'Coach' aan naar je eigen naam. Voor elke extra coach voer je alleen deze regel opnieuw uit.
insert into public.invites (name, role) values ('Coach', 'coach') returning code as jouw_coachcode;
