\set ON_ERROR_STOP on
SELECT current_database() LIKE 'eventrix_phase2_test%' AND inet_server_addr() = '127.0.0.1'::inet AS isolated \gset
\if :isolated
\else
  \echo 'Use a fresh local loopback database with the eventrix_phase2_test prefix.'
  SELECT 1 / 0;
\endif

-- Minimal PostgreSQL stand-in for Supabase Auth and browser database roles.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END;
$$;
CREATE SCHEMA auth;
CREATE TABLE auth.users (id uuid PRIMARY KEY, email text, raw_user_meta_data jsonb);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid;
$$;
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO anon, authenticated, service_role;

\if :{?phase2_setup}
  -- Optional Windows lab fallback when the extension DLL cannot load. The
  -- supplied setup copy must omit only the unneeded extension CREATE lines.
  CREATE FUNCTION public.uuid_generate_v4() RETURNS uuid
    LANGUAGE sql VOLATILE AS 'SELECT pg_catalog.gen_random_uuid()';
  \i :phase2_setup
\else
  \ir ../setup.sql
\endif

-- Include representative permissive policies and a column ACL that can survive an
-- old bootstrap replay. Load upgrade fixtures before applying the repair candidate.
CREATE POLICY "registration_insert_self" ON public.registrations FOR INSERT
  WITH CHECK (participant_id = auth.uid());
CREATE POLICY "event_manage_own" ON public.events FOR ALL USING (organizer_id = auth.uid());
GRANT UPDATE (status) ON public.events TO authenticated;

INSERT INTO auth.users (id, email, raw_user_meta_data)
SELECT ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid,
  'phase2-' || n || '@example.invalid', jsonb_build_object('full_name', 'Fixture ' || n)
FROM generate_series(1, 8) AS n;
UPDATE public.profiles SET role = 'admin' WHERE id = '00000000-0000-0000-0000-000000000001';
UPDATE public.profiles SET role = 'organizer'
WHERE id IN ('00000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000003',
  '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000008');

INSERT INTO public.events (id, organizer_id, title, slug, venue, start_date, end_date,
  registration_deadline, capacity, registration_type, min_team_size, max_team_size, status)
SELECT ('10000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid,
  '00000000-0000-0000-0000-000000000001', 'Fixture event ' || n, 'fixture-event-' || n, 'Campus',
  now() + interval '2 days', now() + interval '3 days', now() + interval '1 day',
  CASE WHEN n IN (3, 4) THEN 1 ELSE 6 END,
  CASE WHEN n IN (5, 6) THEN 'team' ELSE 'individual' END,
  CASE WHEN n = 5 THEN 2 ELSE 1 END, CASE WHEN n IN (5, 6) THEN 3 ELSE 1 END,
  CASE WHEN n IN (1, 2) THEN 'draft' ELSE 'published' END
FROM generate_series(1, 7) AS n;
INSERT INTO public.event_staff (event_id, user_id, staff_role)
VALUES ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000002', 'lead_organizer'),
  ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000003', 'organizer'),
  ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000008', 'judge');
INSERT INTO public.registrations (id, event_id, participant_id, status)
VALUES ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003',
        '00000000-0000-0000-0000-000000000005', 'registered');
