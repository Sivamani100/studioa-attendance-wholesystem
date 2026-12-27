-- 0013_storage_onboarding_and_upsert_rls.sql
-- Allow new authenticated onboarding users (before profiles row creation) to upload their own face captures
-- under {folder}/{auth.uid()}/{file}, and add UPDATE policies needed for storage upsert/replacement.

drop policy if exists "Users upload own face enrollments" on storage.objects;
create policy "Users upload own face enrollments"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'face-enrollments'
    and (storage.foldername(name))[2] = (select auth.uid()::text)
    and (
      (storage.foldername(name))[1] = (select private.current_org_id()::text)
      or not exists (select 1 from public.profiles where id = (select auth.uid()))
    )
  );

drop policy if exists "Users update own face enrollments" on storage.objects;
create policy "Users update own face enrollments"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'face-enrollments'
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  )
  with check (
    bucket_id = 'face-enrollments'
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  );

drop policy if exists "Users update own profile photos" on storage.objects;
create policy "Users update own profile photos"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  )
  with check (
    bucket_id = 'profile-photos'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  );

drop policy if exists "Users update own attendance captures" on storage.objects;
create policy "Users update own attendance captures"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'attendance-captures'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  )
  with check (
    bucket_id = 'attendance-captures'
    and (storage.foldername(name))[1] = (select private.current_org_id()::text)
    and (storage.foldername(name))[2] = (select auth.uid()::text)
  );
