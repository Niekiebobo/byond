-- BYOND-update: goedkeuring door de coach, agenda en pakketten.
-- Plak dit in Supabase > SQL Editor en klik op Run. Bestaande accounts en voortgang blijven staan.
-- Je kunt dit veilig nog een keer uitvoeren.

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
