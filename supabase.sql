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

-- Links en to-do's
create table if not exists public.settings (
  key text primary key check (key in ('drive','docs_video','docs_text','tv_video')),
  value text not null default '' check (char_length(value) <= 1500)
);
create table if not exists public.tasks (
  id bigint generated always as identity primary key,
  student_id uuid not null references public.profiles on delete cascade,
  appointment_id bigint not null references public.appointments on delete cascade,
  body text not null check (char_length(body) between 1 and 200),
  done boolean not null default false
);
create index if not exists tasks_student on public.tasks (student_id);
alter table public.settings enable row level security;
alter table public.tasks    enable row level security;

drop policy if exists "lezen" on public.settings;
drop policy if exists "coach beheert" on public.settings;
create policy "lezen" on public.settings for select to authenticated using (exists (select 1 from public.profiles where id = auth.uid()));
create policy "coach beheert" on public.settings for all to authenticated using (public.is_coach()) with check (public.is_coach());

-- De coach maakt en verwijdert taken; afvinken mag de student zelf ook.
drop policy if exists "lezen" on public.tasks;
drop policy if exists "afvinken" on public.tasks;
drop policy if exists "coach maakt" on public.tasks;
drop policy if exists "coach verwijdert" on public.tasks;
create policy "lezen" on public.tasks for select to authenticated using (student_id = auth.uid() or public.is_coach());
create policy "afvinken" on public.tasks for update to authenticated
  using (student_id = auth.uid() or public.is_coach()) with check (student_id = auth.uid() or public.is_coach());
create policy "coach maakt" on public.tasks for insert to authenticated
  with check (public.is_coach() and exists (select 1 from public.appointments a where a.id = appointment_id and a.student_id = tasks.student_id));
create policy "coach verwijdert" on public.tasks for delete to authenticated using (public.is_coach());

revoke all on public.settings, public.tasks from anon, authenticated;
grant select, insert, update, delete on public.settings to authenticated;
grant select, delete on public.tasks to authenticated;
grant insert (student_id, appointment_id, body) on public.tasks to authenticated;
grant update (done) on public.tasks to authenticated;
notify pgrst, 'reload schema';

-- Gekochte pakketten
alter table public.packages add column if not exists calls int not null default 0 check (calls between 0 and 200);
create table if not exists public.purchases (
  id bigint generated always as identity primary key,
  student_id uuid not null references public.profiles on delete cascade,
  package_id bigint references public.packages on delete set null,
  name text not null check (char_length(name) between 1 and 80), -- vastgelegd op het moment van koppelen
  calls int not null default 0 check (calls between 0 and 200),
  created_at timestamptz not null default now()
);
create index if not exists purchases_student on public.purchases (student_id);
alter table public.purchases enable row level security;
drop policy if exists "lezen" on public.purchases;
drop policy if exists "coach beheert" on public.purchases;
create policy "lezen" on public.purchases for select to authenticated using (student_id = auth.uid() or public.is_coach());
create policy "coach beheert" on public.purchases for all to authenticated using (public.is_coach()) with check (public.is_coach());
revoke all on public.purchases from anon, authenticated;
grant select, insert, delete on public.purchases to authenticated;
notify pgrst, 'reload schema';

-- Betalingen per 4 weken
create table if not exists public.payments (
  id bigint generated always as identity primary key,
  student_id uuid not null references public.profiles on delete cascade,
  block int not null check (block between 1 and 500), -- 1 = week 1-4, 2 = week 5-8, enzovoort
  student_at timestamptz, -- student: ik heb betaald
  coach_at timestamptz,   -- coach: betaling is binnen
  unique (student_id, block)
);
alter table public.payments enable row level security;
drop policy if exists "lezen" on public.payments;
drop policy if exists "coach beheert" on public.payments;
create policy "lezen" on public.payments for select to authenticated using (student_id = auth.uid() or public.is_coach());
create policy "coach beheert" on public.payments for all to authenticated using (public.is_coach()) with check (public.is_coach());
revoke all on public.payments from anon, authenticated;
grant select, delete on public.payments to authenticated;
grant insert (student_id, block) on public.payments to authenticated;
grant update (coach_at) on public.payments to authenticated;

-- De student vinkt alleen zijn eigen rondje aan, en alleen zolang de coach nog niet heeft bevestigd.
create or replace function public.student_paid(pid bigint, is_paid boolean) returns void
language sql security definer set search_path = '' as $$
  update public.payments set student_at = case when is_paid then now() end
  where id = pid and student_id = auth.uid() and coach_at is null;
$$;
revoke execute on function public.student_paid(bigint, boolean) from public, anon;
grant execute on function public.student_paid(bigint, boolean) to authenticated;
-- Week 1 begint op de dag dat het eerste pakket is gekoppeld; een coach kan de datum aanpassen.
alter table public.plans add column if not exists start_on date;
insert into public.plans (student_id, start_on)
  select student_id, (min(created_at) at time zone 'Europe/Amsterdam')::date from public.purchases group by student_id
on conflict (student_id) do update set start_on = coalesce(public.plans.start_on, excluded.start_on);
notify pgrst, 'reload schema';

-- Studenten op inactief zetten
alter table public.profiles add column if not exists active boolean not null default true;
grant update (active) on public.profiles to authenticated;
drop policy if exists "coach zet actief" on public.profiles;
create policy "coach zet actief" on public.profiles for update to authenticated
  using (public.is_coach() and role = 'student') with check (public.is_coach() and role = 'student');

-- Een inactieve student kan alles nog bekijken en berichten sturen, maar niets meer aanpassen.
create or replace function public.may_write(sid uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.is_coach() or (sid = auth.uid() and exists (select 1 from public.profiles where id = sid and active));
$$;
revoke execute on function public.may_write(uuid) from public, anon;
grant execute on function public.may_write(uuid) to authenticated;

drop policy if exists "voortgang" on public.progress;
drop policy if exists "voortgang lezen" on public.progress;
drop policy if exists "voortgang maken" on public.progress;
drop policy if exists "voortgang wijzigen" on public.progress;
drop policy if exists "voortgang verwijderen" on public.progress;
create policy "voortgang lezen" on public.progress for select to authenticated using (student_id = auth.uid() or public.is_coach());
create policy "voortgang maken" on public.progress for insert to authenticated with check (public.may_write(student_id));
create policy "voortgang wijzigen" on public.progress for update to authenticated using (public.may_write(student_id)) with check (public.may_write(student_id));
create policy "voortgang verwijderen" on public.progress for delete to authenticated using (public.may_write(student_id));

drop policy if exists "notities maken" on public.notes;
drop policy if exists "notities wijzigen" on public.notes;
create policy "notities maken" on public.notes for insert to authenticated with check (student_id = auth.uid() and public.may_write(student_id));
create policy "notities wijzigen" on public.notes for update to authenticated
  using (student_id = auth.uid() and public.may_write(student_id)) with check (student_id = auth.uid() and public.may_write(student_id));

drop policy if exists "afvinken" on public.tasks;
create policy "afvinken" on public.tasks for update to authenticated using (public.may_write(student_id)) with check (public.may_write(student_id));

create or replace function public.student_paid(pid bigint, is_paid boolean) returns void
language sql security definer set search_path = '' as $$
  update public.payments set student_at = case when is_paid then now() end
  where id = pid and student_id = auth.uid() and coach_at is null and public.may_write(student_id);
$$;
create or replace function public.student_appointment(aid bigint, txt text default null, is_done boolean default null) returns void
language sql security definer set search_path = '' as $$
  update public.appointments set learned = coalesce(txt, learned),
    done = case when kind = 'deadline' then coalesce(is_done, done) else done end
  where id = aid and student_id = auth.uid() and public.may_write(student_id);
$$;
notify pgrst, 'reload schema';

-- Pas 'Coach' aan naar je eigen naam. Voor elke extra coach voer je alleen deze regel opnieuw uit.
insert into public.invites (name, role) values ('Coach', 'coach') returning code as jouw_coachcode;
