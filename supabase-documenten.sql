-- BYOND-update: documenten (templates en ingeleverde bestanden).
-- Plak dit in Supabase > SQL Editor en klik op Run. Bestaande accounts en voortgang blijven staan.
-- Je kunt dit veilig nog een keer uitvoeren.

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
