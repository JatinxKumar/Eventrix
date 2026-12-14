-- Forward-only candidate for the inspected Eventrix baseline. Review before promotion
-- into the active migration directory. Run through a transaction-aware migration runner.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL search_path = pg_catalog;

-- Freeze writes to the repaired tables for the preflight, backfill and policy swap.
LOCK TABLE public.profiles, public.events, public.event_staff, public.registrations,
  public.teams, public.team_members IN SHARE ROW EXCLUSIVE MODE;

DO $$
BEGIN
  IF to_regprocedure('public.is_admin()') IS NULL
     OR to_regprocedure('public.is_event_staff(uuid)') IS NULL
     OR to_regprocedure('public.can_manage_event(uuid)') IS NULL
     OR to_regprocedure('eventrix_private.is_admin()') IS NOT NULL
     OR to_regprocedure('eventrix_private.is_event_staff(uuid)') IS NOT NULL
     OR to_regprocedure('eventrix_private.can_manage_event(uuid)') IS NOT NULL THEN
    RAISE EXCEPTION 'Foundation helper signatures differ from the reviewed baseline; inspect before applying.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_attribute WHERE attrelid = 'public.team_members'::regclass
      AND attname = 'participant_id' AND NOT attisdropped
  ) OR EXISTS (
    SELECT 1 FROM pg_attribute WHERE attrelid = 'public.team_members'::regclass
      AND attname = 'user_id' AND NOT attisdropped
  ) THEN
    RAISE EXCEPTION 'Unexpected team_members identity columns. Inspect and reconcile before applying.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.registrations GROUP BY event_id, participant_id HAVING count(*) > 1
  ) OR EXISTS (
    SELECT 1 FROM public.team_members m JOIN public.teams t ON t.id = m.team_id
    WHERE t.status <> 'cancelled'
    GROUP BY t.event_id, m.participant_id HAVING count(*) > 1
  ) OR EXISTS (
    SELECT 1 FROM public.event_staff WHERE staff_role = 'lead_organizer'
    GROUP BY event_id HAVING count(*) > 1
  ) OR EXISTS (
    SELECT 1 FROM public.event_staff s JOIN public.profiles p ON p.id = s.user_id
    WHERE p.role <> 'organizer'
  ) OR EXISTS (
    SELECT 1 FROM public.registrations r JOIN public.teams t ON t.id = r.team_id
    WHERE t.event_id <> r.event_id
  ) OR EXISTS (
    SELECT 1 FROM public.teams t WHERE t.status <> 'cancelled'
      AND NOT EXISTS (
        SELECT 1 FROM public.team_members m
        WHERE m.team_id = t.id AND m.participant_id = t.leader_id
      )
  ) OR EXISTS (
    SELECT 1 FROM public.events e JOIN public.profiles p ON p.id = e.organizer_id
    WHERE p.role = 'organizer' AND NOT EXISTS (
      SELECT 1 FROM public.event_staff s
      WHERE s.event_id = e.id AND s.user_id = e.organizer_id
    )
  ) OR EXISTS (
    SELECT 1 FROM public.registrations r WHERE r.status NOT IN ('registered', 'confirmed', 'cancelled')
  ) OR EXISTS (
    SELECT 1 FROM public.events e JOIN public.registrations r ON r.event_id = e.id
    WHERE r.status IN ('registered', 'confirmed')
    GROUP BY e.id, e.capacity HAVING e.capacity IS NULL OR e.capacity < count(*)
  ) THEN
    RAISE EXCEPTION 'Conflicting Eventrix rows need review. Run the inspection SQL; no rows were discarded.';
  END IF;
END;
$$;

-- Existing registered rows represent occupied seats. Preserve their identity and
-- original registration date. Legacy passes receive missing references and tokens.
ALTER TABLE public.registrations DROP CONSTRAINT registrations_status_check;
UPDATE public.registrations
SET status = 'confirmed'
WHERE status = 'registered';
UPDATE public.registrations
SET registration_ref = coalesce(registration_ref, 'EVX-' || upper(replace(gen_random_uuid()::text, '-', ''))),
    attendance_token = coalesce(attendance_token, replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
WHERE status = 'confirmed' AND (registration_ref IS NULL OR attendance_token IS NULL);
ALTER TABLE public.registrations
  ALTER COLUMN status SET DEFAULT 'confirmed',
  ADD CONSTRAINT registrations_status_check CHECK (status IN ('confirmed', 'cancelled'));

-- The target retains its existing unique (event_id, participant_id) constraint.
-- An active membership is unique across teams for the same event. The nullable
-- derived key keeps cancelled team rows and their membership history intact.
ALTER TABLE public.team_members ADD COLUMN active_event_id uuid;
UPDATE public.team_members m SET active_event_id = t.event_id
FROM public.teams t WHERE t.id = m.team_id AND t.status <> 'cancelled';
CREATE UNIQUE INDEX team_members_one_active_team_per_event
  ON public.team_members (active_event_id, participant_id) WHERE active_event_id IS NOT NULL;
CREATE UNIQUE INDEX event_staff_one_lead_per_event
  ON public.event_staff (event_id) WHERE staff_role = 'lead_organizer';
CREATE INDEX registrations_confirmed_event_idx ON public.registrations (event_id) WHERE status = 'confirmed';
ALTER TABLE public.events ADD COLUMN registration_revision bigint NOT NULL DEFAULT 0;

-- Existing policies on attendance, rounds, results and certificates keep their
-- helper dependencies by OID when the helpers move out of the API schema.
-- The hosted is_team_member(uuid) helper keeps its signature, owner and ACL.
CREATE SCHEMA IF NOT EXISTS eventrix_private;
REVOKE ALL ON SCHEMA eventrix_private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA eventrix_private TO authenticated;
ALTER FUNCTION public.is_admin() SET SCHEMA eventrix_private;
ALTER FUNCTION public.is_event_staff(uuid) SET SCHEMA eventrix_private;
ALTER FUNCTION public.can_manage_event(uuid) SET SCHEMA eventrix_private;

CREATE OR REPLACE FUNCTION eventrix_private.is_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'
  );
$$;

CREATE OR REPLACE FUNCTION eventrix_private.is_event_staff(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.event_staff s JOIN public.profiles p ON p.id = s.user_id
    WHERE s.event_id = p_event_id AND s.user_id = auth.uid() AND p.role = 'organizer'
  );
$$;

CREATE OR REPLACE FUNCTION eventrix_private.can_manage_event(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT auth.uid() IS NOT NULL AND (
    eventrix_private.is_admin() OR EXISTS (
      SELECT 1 FROM public.event_staff s JOIN public.profiles p ON p.id = s.user_id
      WHERE s.event_id = p_event_id AND s.user_id = auth.uid() AND p.role = 'organizer'
        AND s.staff_role IN ('lead_organizer', 'organizer')
    )
  );
$$;

CREATE FUNCTION eventrix_private.can_read_team(p_team_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.teams t WHERE t.id = p_team_id AND (
      t.leader_id = auth.uid()
      OR eventrix_private.can_manage_event(t.event_id)
      OR EXISTS (
        SELECT 1 FROM public.team_members m WHERE m.team_id = t.id AND m.participant_id = auth.uid()
      )
    )
  );
$$;

CREATE FUNCTION eventrix_private.has_event_registration(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.registrations r WHERE r.event_id = p_event_id AND r.participant_id = auth.uid()
  );
$$;

-- Replace only the audited foundation policies. Abort on an unfamiliar policy
-- so an extra permissive rule cannot silently survive this migration.
DO $$
DECLARE known record;
BEGIN
  FOR known IN
    SELECT tablename, policyname FROM pg_policies
    WHERE schemaname = 'public' AND tablename IN (
      'profiles', 'events', 'event_staff', 'registrations', 'teams', 'team_members'
    )
  LOOP
    IF (known.tablename || '/' || known.policyname) <> ALL (ARRAY[
      'profiles/profile_select_self', 'profiles/profile_update_self', 'profiles/profile_admin_all',
      'events/event_select_published', 'events/event_staff_select', 'events/event_staff_update',
      'events/event_admin_all', 'events/event_manage_own', 'events/Assigned staff can view assigned events',
      'events/Assigned staff can update assigned events',
      'event_staff/Admins manage all event_staff', 'event_staff/Staff can view own assignments',
      'registrations/registration_insert_self', 'registrations/registration_select_self',
      'registrations/registration_organizer_view', 'registrations/registration_admin_all',
      'teams/team_insert_self', 'teams/team_select_owner', 'teams/team_select_member_or_leader',
      'teams/team_organizer_view', 'teams/team_admin_all',
      'team_members/team_member_select_self', 'team_members/team_member_organizer_view',
      'team_members/team_member_admin_all'
    ]) THEN
      RAISE EXCEPTION 'Unreviewed RLS policy %.%', known.tablename, known.policyname;
    END IF;
    EXECUTE format('DROP POLICY %I ON public.%I', known.policyname, known.tablename);
  END LOOP;
END;
$$;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.event_staff ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.registrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.team_members ENABLE ROW LEVEL SECURITY;

CREATE POLICY profile_read ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR eventrix_private.is_admin());
CREATE POLICY profile_edit_self ON public.profiles FOR UPDATE TO authenticated
  USING (id = auth.uid()) WITH CHECK (id = auth.uid());
CREATE POLICY event_public_read ON public.events FOR SELECT TO anon, authenticated
  USING (status IN ('published', 'ongoing', 'completed'));
CREATE POLICY event_scoped_read ON public.events FOR SELECT TO authenticated
  USING (eventrix_private.is_admin() OR eventrix_private.is_event_staff(id)
    OR (status = 'cancelled' AND eventrix_private.has_event_registration(id)));
CREATE POLICY event_admin_create ON public.events FOR INSERT TO authenticated
  WITH CHECK (eventrix_private.is_admin() AND organizer_id = auth.uid() AND status = 'draft');
CREATE POLICY event_manage_settings ON public.events FOR UPDATE TO authenticated
  USING (eventrix_private.can_manage_event(id)) WITH CHECK (eventrix_private.can_manage_event(id));
CREATE POLICY staff_scoped_read ON public.event_staff FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR eventrix_private.can_manage_event(event_id));
CREATE POLICY registration_scoped_read ON public.registrations FOR SELECT TO authenticated
  USING (participant_id = auth.uid() OR eventrix_private.can_manage_event(event_id));
CREATE POLICY team_scoped_read ON public.teams FOR SELECT TO authenticated
  USING (eventrix_private.can_read_team(id));
CREATE POLICY membership_scoped_read ON public.team_members FOR SELECT TO authenticated
  USING (eventrix_private.can_read_team(team_id));

REVOKE ALL ON public.profiles, public.events, public.event_staff, public.registrations,
  public.teams, public.team_members, public.attendance, public.rounds,
  public.results, public.certificates FROM PUBLIC, anon, authenticated;

-- Table-level REVOKE does not remove separately issued column grants.
DO $$
DECLARE entry record;
BEGIN
  FOR entry IN
    SELECT table_name, column_name FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name IN (
      'profiles', 'events', 'event_staff', 'registrations', 'teams', 'team_members',
      'attendance', 'rounds', 'results', 'certificates'
    )
  LOOP
    EXECUTE format('REVOKE ALL (%I) ON public.%I FROM PUBLIC, anon, authenticated',
      entry.column_name, entry.table_name);
  END LOOP;
END;
$$;

GRANT SELECT ON public.events TO anon;
GRANT SELECT ON public.profiles, public.events, public.event_staff, public.registrations,
  public.teams, public.team_members, public.attendance, public.rounds, public.results,
  public.certificates TO authenticated;
GRANT UPDATE (full_name, roll_number, university, department, academic_year, phone, updated_at)
  ON public.profiles TO authenticated;
GRANT INSERT (organizer_id, title, slug, short_description, description, rules, category,
  venue, cover_image, start_date, end_date, registration_deadline, capacity, registration_type,
  min_team_size, max_team_size, status) ON public.events TO authenticated;
GRANT UPDATE (title, short_description, description, rules, category, venue, cover_image,
  start_date, end_date, registration_deadline, capacity, registration_type, min_team_size,
  max_team_size) ON public.events TO authenticated;

-- The four future feature tables keep their existing scoped RLS, including
-- admin access, but cannot be mutated by browser roles before their workflows ship.

CREATE OR REPLACE FUNCTION public.prevent_profile_role_self_change()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.role IS DISTINCT FROM OLD.role AND auth.uid() IS NOT NULL THEN
    IF auth.uid() = OLD.id OR NOT eventrix_private.is_admin() THEN
      RAISE EXCEPTION 'Role change denied.' USING ERRCODE = '42501';
    END IF;
  END IF;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

-- Preserve the verified Supabase Auth signup trigger and its existing behavior.
ALTER FUNCTION public.handle_new_user() SET search_path = pg_catalog;

CREATE OR REPLACE FUNCTION public.promote_participant_to_organizer(p_user_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  IF NOT eventrix_private.is_admin() OR p_user_id = auth.uid() THEN
    RAISE EXCEPTION 'Promotion denied.' USING ERRCODE = '42501';
  END IF;
  UPDATE public.profiles SET role = 'organizer' WHERE id = p_user_id AND role = 'participant';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Target must be an existing participant.' USING ERRCODE = '22023';
  END IF;
END;
$$;

CREATE FUNCTION eventrix_private.derive_membership_event()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog AS $$
BEGIN
  SELECT CASE WHEN t.status <> 'cancelled' THEN t.event_id END
    INTO NEW.active_event_id FROM public.teams t WHERE t.id = NEW.team_id FOR SHARE;
  RETURN NEW;
END;
$$;
CREATE TRIGGER eventrix_derive_membership_event BEFORE INSERT OR UPDATE ON public.team_members
  FOR EACH ROW EXECUTE FUNCTION eventrix_private.derive_membership_event();

CREATE FUNCTION eventrix_private.sync_membership_event()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog AS $$
BEGIN
  IF NEW.event_id IS DISTINCT FROM OLD.event_id THEN
    RAISE EXCEPTION 'A team cannot move between events.' USING ERRCODE = '23514';
  END IF;
  IF (NEW.status = 'cancelled') <> (OLD.status = 'cancelled') THEN
    UPDATE public.team_members SET active_event_id = NULL WHERE team_id = NEW.id;
  END IF;
  RETURN NULL;
END;
$$;
CREATE TRIGGER eventrix_sync_membership_event AFTER UPDATE OF status, event_id ON public.teams
  FOR EACH ROW EXECUTE FUNCTION eventrix_private.sync_membership_event();

CREATE FUNCTION eventrix_private.guard_event_settings()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  IF ROW(NEW.capacity, NEW.registration_deadline, NEW.start_date, NEW.end_date,
         NEW.registration_type, NEW.min_team_size, NEW.max_team_size)
     IS DISTINCT FROM
     ROW(OLD.capacity, OLD.registration_deadline, OLD.start_date, OLD.end_date,
         OLD.registration_type, OLD.min_team_size, OLD.max_team_size) THEN
    IF NEW.capacity IS NULL OR NEW.capacity < 1 OR NEW.registration_deadline IS NULL
       OR NEW.registration_deadline > NEW.start_date OR NEW.end_date <= NEW.start_date
       OR (NEW.registration_type = 'team' AND (NEW.min_team_size IS NULL OR NEW.max_team_size IS NULL
         OR NEW.min_team_size < 1 OR NEW.max_team_size < NEW.min_team_size
         OR NEW.min_team_size > NEW.capacity)) THEN
      RAISE EXCEPTION 'Invalid event capacity, dates or team limits.' USING ERRCODE = '23514';
    END IF;
    IF NEW.capacity < (SELECT count(*) FROM public.registrations r
                        WHERE r.event_id = OLD.id AND r.status = 'confirmed') THEN
      RAISE EXCEPTION 'Capacity is below occupied seats.' USING ERRCODE = '23514';
    END IF;
    IF ROW(NEW.registration_type, NEW.min_team_size, NEW.max_team_size) IS DISTINCT FROM
       ROW(OLD.registration_type, OLD.min_team_size, OLD.max_team_size)
       AND (EXISTS (
         SELECT 1 FROM public.registrations r WHERE r.event_id = OLD.id AND r.status = 'confirmed'
       ) OR EXISTS (
         SELECT 1 FROM public.teams t WHERE t.event_id = OLD.id AND t.status <> 'cancelled'
       )) THEN
      RAISE EXCEPTION 'Registration type and team limits are locked by existing entries.' USING ERRCODE = '23514';
    END IF;
  END IF;
  IF TG_OP = 'UPDATE' AND ROW(NEW.*) IS DISTINCT FROM ROW(OLD.*) THEN
    NEW.updated_at := now();
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER eventrix_guard_event_settings BEFORE UPDATE ON public.events
  FOR EACH ROW EXECUTE FUNCTION eventrix_private.guard_event_settings();

CREATE OR REPLACE FUNCTION public.transition_event_status(p_event_id uuid, p_new_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  event_row public.events%ROWTYPE;
  actor_is_admin boolean := eventrix_private.is_admin();
BEGIN
  IF NOT actor_is_admin AND NOT eventrix_private.is_event_staff(p_event_id) THEN
    RAISE EXCEPTION 'Event transition denied.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO event_row FROM public.events WHERE id = p_event_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE = '22023'; END IF;
  IF NOT actor_is_admin AND NOT EXISTS (
    SELECT 1 FROM public.event_staff s JOIN public.profiles p ON p.id = s.user_id
    WHERE s.event_id = p_event_id AND s.user_id = auth.uid()
      AND s.staff_role = 'lead_organizer' AND p.role = 'organizer'
  ) THEN
    RAISE EXCEPTION 'Event transition denied.' USING ERRCODE = '42501';
  END IF;

  CASE p_new_status
    WHEN 'published' THEN
      IF event_row.status <> 'draft' OR length(trim(event_row.title)) < 3
         OR length(trim(coalesce(event_row.venue, ''))) < 2
         OR length(trim(coalesce(event_row.slug, ''))) < 2
         OR event_row.end_date <= event_row.start_date OR event_row.registration_deadline IS NULL
         OR event_row.registration_deadline > event_row.start_date OR event_row.capacity IS NULL
         OR event_row.capacity < 1 OR (event_row.registration_type = 'team'
           AND (event_row.min_team_size IS NULL OR event_row.max_team_size IS NULL
             OR event_row.min_team_size < 1 OR event_row.max_team_size < event_row.min_team_size
             OR event_row.min_team_size > event_row.capacity)) THEN
        RAISE EXCEPTION 'Only a valid draft can be published.' USING ERRCODE = '23514';
      END IF;
    WHEN 'ongoing' THEN
      IF event_row.status <> 'published' THEN
        RAISE EXCEPTION 'Only published events can start.' USING ERRCODE = '23514';
      END IF;
    WHEN 'completed' THEN
      IF event_row.status <> 'ongoing' THEN
        RAISE EXCEPTION 'Only ongoing events can complete.' USING ERRCODE = '23514';
      END IF;
    WHEN 'cancelled' THEN
      IF NOT actor_is_admin THEN RAISE EXCEPTION 'Only admins can cancel.' USING ERRCODE = '42501'; END IF;
      IF event_row.status NOT IN ('draft', 'published', 'ongoing') THEN
        RAISE EXCEPTION 'The event can no longer be cancelled.' USING ERRCODE = '23514';
      END IF;
    ELSE
      RAISE EXCEPTION 'Invalid lifecycle target.' USING ERRCODE = '22023';
  END CASE;
  UPDATE public.events SET status = p_new_status WHERE id = p_event_id;
END;
$$;

-- All registration mutations take the same event write lock before rechecking
-- the deadline, eligibility and capacity. Updating the revision also makes a
-- stale repeatable-read writer retry instead of counting against an old snapshot.
CREATE FUNCTION eventrix_private.lock_registration_event(p_event_id uuid)
RETURNS public.events LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog AS $$
DECLARE event_row public.events%ROWTYPE;
BEGIN
  UPDATE public.events SET registration_revision = registration_revision + 1
  WHERE id = p_event_id RETURNING * INTO event_row;
  IF NOT FOUND OR event_row.status <> 'published' OR event_row.registration_deadline IS NULL
     OR event_row.registration_deadline <= clock_timestamp() THEN
    RAISE EXCEPTION 'Event registration is closed.' USING ERRCODE = '23514';
  END IF;
  RETURN event_row;
END;
$$;

CREATE FUNCTION eventrix_private.require_participant()
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog AS $$
DECLARE actor uuid := auth.uid();
BEGIN
  PERFORM 1 FROM public.profiles WHERE id = actor AND role = 'participant' FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Participant account required.' USING ERRCODE = '42501'; END IF;
  RETURN actor;
END;
$$;

CREATE FUNCTION eventrix_private.confirm_registration(p_event_id uuid, p_participant uuid, p_team_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog AS $$
DECLARE registration_id uuid;
BEGIN
  INSERT INTO public.registrations AS r
    (event_id, participant_id, team_id, status, registration_ref, attendance_token)
  VALUES (p_event_id, p_participant, p_team_id, 'confirmed',
    'EVX-' || upper(replace(gen_random_uuid()::text, '-', '')),
    replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''))
  ON CONFLICT (event_id, participant_id) DO UPDATE
    SET status = 'confirmed', team_id = EXCLUDED.team_id,
        registration_ref = coalesce(r.registration_ref, EXCLUDED.registration_ref),
        attendance_token = EXCLUDED.attendance_token
    WHERE r.status = 'cancelled' AND r.team_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM public.attendance a WHERE a.registration_id = r.id)
      AND NOT EXISTS (SELECT 1 FROM public.results s WHERE s.registration_id = r.id)
      AND NOT EXISTS (SELECT 1 FROM public.certificates c WHERE c.registration_id = r.id)
  RETURNING r.id INTO registration_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'A registration already exists for this participant.' USING ERRCODE = '23505';
  END IF;
  RETURN registration_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.register_individual_for_event(p_event_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  actor uuid := eventrix_private.require_participant();
  event_row public.events%ROWTYPE;
BEGIN
  event_row := eventrix_private.lock_registration_event(p_event_id);
  IF event_row.registration_type <> 'individual' OR event_row.capacity IS NULL
     OR event_row.capacity <= (SELECT count(*) FROM public.registrations r
                               WHERE r.event_id = p_event_id AND r.status = 'confirmed') THEN
    RAISE EXCEPTION 'Individual registration is unavailable or full.' USING ERRCODE = '23514';
  END IF;
  RETURN eventrix_private.confirm_registration(p_event_id, actor, NULL);
END;
$$;

CREATE OR REPLACE FUNCTION public.create_event_team(p_event_id uuid, p_team_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  actor uuid := eventrix_private.require_participant();
  event_row public.events%ROWTYPE;
  team_key uuid;
BEGIN
  event_row := eventrix_private.lock_registration_event(p_event_id);
  IF event_row.registration_type <> 'team' OR event_row.max_team_size IS NULL OR event_row.max_team_size < 1
     OR p_team_name IS NULL OR length(trim(p_team_name)) < 2 THEN
    RAISE EXCEPTION 'Team registration is unavailable or the team name is invalid.' USING ERRCODE = '23514';
  END IF;
  INSERT INTO public.teams (event_id, name, leader_id, invite_code)
  VALUES (p_event_id, trim(p_team_name), actor, upper(replace(gen_random_uuid()::text, '-', '')))
  RETURNING id INTO team_key;
  INSERT INTO public.team_members (team_id, participant_id) VALUES (team_key, actor);
  RETURN team_key;
END;
$$;

CREATE OR REPLACE FUNCTION public.join_event_team(p_event_id uuid, p_invite_code text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  actor uuid := eventrix_private.require_participant();
  event_row public.events%ROWTYPE;
  team_key uuid;
BEGIN
  event_row := eventrix_private.lock_registration_event(p_event_id);
  IF event_row.registration_type <> 'team' OR event_row.max_team_size IS NULL THEN
    RAISE EXCEPTION 'Team registration is unavailable.' USING ERRCODE = '23514';
  END IF;
  SELECT id INTO team_key FROM public.teams
  WHERE event_id = p_event_id AND invite_code = upper(trim(p_invite_code)) AND status = 'draft'
  FOR UPDATE;
  IF NOT FOUND OR event_row.max_team_size <= (
    SELECT count(*) FROM public.team_members m WHERE m.team_id = team_key
  ) THEN
    RAISE EXCEPTION 'Invite invalid or team unavailable.' USING ERRCODE = '23514';
  END IF;
  INSERT INTO public.team_members (team_id, participant_id) VALUES (team_key, actor);
  RETURN team_key;
END;
$$;

CREATE OR REPLACE FUNCTION public.finalize_team_registration(p_team_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  actor uuid := eventrix_private.require_participant();
  event_row public.events%ROWTYPE;
  team_row public.teams%ROWTYPE;
  member_count integer;
  participant_key uuid;
BEGIN
  SELECT * INTO team_row FROM public.teams WHERE id = p_team_id AND leader_id = actor;
  IF NOT FOUND THEN RAISE EXCEPTION 'Team finalization denied.' USING ERRCODE = '42501'; END IF;
  event_row := eventrix_private.lock_registration_event(team_row.event_id);
  SELECT * INTO team_row FROM public.teams WHERE id = p_team_id AND leader_id = actor FOR UPDATE;
  IF NOT FOUND OR team_row.status <> 'draft' OR event_row.registration_type <> 'team' THEN
    RAISE EXCEPTION 'The team cannot be finalized.' USING ERRCODE = '23514';
  END IF;
  SELECT count(*) INTO member_count FROM public.team_members WHERE team_id = p_team_id;
  IF event_row.min_team_size IS NULL OR event_row.max_team_size IS NULL OR event_row.capacity IS NULL
     OR member_count NOT BETWEEN event_row.min_team_size AND event_row.max_team_size
     OR event_row.capacity < member_count + (SELECT count(*) FROM public.registrations r
                                            WHERE r.event_id = event_row.id AND r.status = 'confirmed')
     OR NOT EXISTS (
       SELECT 1 FROM public.team_members WHERE team_id = p_team_id AND participant_id = actor
     ) THEN
    RAISE EXCEPTION 'Team size, leadership or remaining capacity is invalid.' USING ERRCODE = '23514';
  END IF;
  FOR participant_key IN
    SELECT p.id FROM public.team_members m JOIN public.profiles p ON p.id = m.participant_id
    WHERE m.team_id = p_team_id AND p.role = 'participant' ORDER BY p.id FOR SHARE OF p
  LOOP
    PERFORM eventrix_private.confirm_registration(event_row.id, participant_key, p_team_id);
    member_count := member_count - 1;
  END LOOP;
  IF member_count <> 0 THEN
    RAISE EXCEPTION 'All team members must have participant accounts.' USING ERRCODE = '23514';
  END IF;
  UPDATE public.teams SET status = 'confirmed' WHERE id = p_team_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_individual_registration(p_registration_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  actor uuid := eventrix_private.require_participant();
  event_key uuid;
BEGIN
  SELECT event_id INTO event_key FROM public.registrations
  WHERE id = p_registration_id AND participant_id = actor AND team_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cancellation denied.' USING ERRCODE = '42501'; END IF;
  PERFORM eventrix_private.lock_registration_event(event_key);
  UPDATE public.registrations r SET status = 'cancelled', attendance_token = NULL
  WHERE r.id = p_registration_id AND r.participant_id = actor AND r.team_id IS NULL
    AND r.status = 'confirmed'
    AND NOT EXISTS (SELECT 1 FROM public.attendance a WHERE a.registration_id = r.id)
    AND NOT EXISTS (SELECT 1 FROM public.results s WHERE s.registration_id = r.id)
    AND NOT EXISTS (SELECT 1 FROM public.certificates c WHERE c.registration_id = r.id);
  IF NOT FOUND THEN RAISE EXCEPTION 'Registration cannot be cancelled.' USING ERRCODE = '23514'; END IF;
END;
$$;

CREATE FUNCTION public.remove_draft_team_member(p_team_id uuid, p_participant_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  actor uuid := eventrix_private.require_participant();
  team_row public.teams%ROWTYPE;
BEGIN
  SELECT t.* INTO team_row FROM public.teams t WHERE t.id = p_team_id
    AND (t.leader_id = actor OR (p_participant_id = actor AND EXISTS (
      SELECT 1 FROM public.team_members m WHERE m.team_id = t.id AND m.participant_id = actor
    )));
  IF NOT FOUND THEN RAISE EXCEPTION 'Membership change denied.' USING ERRCODE = '42501'; END IF;
  PERFORM eventrix_private.lock_registration_event(team_row.event_id);
  SELECT * INTO team_row FROM public.teams WHERE id = p_team_id FOR UPDATE;
  IF NOT FOUND OR team_row.status <> 'draft' OR p_participant_id = team_row.leader_id THEN
    RAISE EXCEPTION 'Only a non-leader can be removed from a draft team.' USING ERRCODE = '23514';
  END IF;
  DELETE FROM public.team_members WHERE team_id = p_team_id AND participant_id = p_participant_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Membership no longer exists.' USING ERRCODE = '22023'; END IF;
END;
$$;

CREATE FUNCTION eventrix_private.lock_admin_event(p_event_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path = pg_catalog AS $$
BEGIN
  IF NOT eventrix_private.is_admin() THEN
    RAISE EXCEPTION 'Event staffing requires an administrator.' USING ERRCODE = '42501';
  END IF;
  PERFORM 1 FROM public.events WHERE id = p_event_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE = '22023'; END IF;
END;
$$;

CREATE FUNCTION public.assign_event_staff(p_event_id uuid, p_user_ids uuid[], p_lead_user_id uuid DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  PERFORM eventrix_private.lock_admin_event(p_event_id);
  IF coalesce(cardinality(p_user_ids), 0) = 0 OR EXISTS (
    SELECT 1 FROM unnest(p_user_ids) AS requested(user_id)
    LEFT JOIN public.profiles p ON p.id = requested.user_id AND p.role = 'organizer'
    WHERE p.id IS NULL
  ) OR (p_lead_user_id IS NOT NULL AND NOT (p_lead_user_id = ANY(p_user_ids))) THEN
    RAISE EXCEPTION 'Supply eligible organizers and an optional lead from that list.' USING ERRCODE = '22023';
  END IF;
  INSERT INTO public.event_staff (event_id, user_id, staff_role, assigned_by)
  SELECT p_event_id, u.user_id,
    CASE WHEN u.user_id = p_lead_user_id THEN 'lead_organizer' ELSE 'organizer' END, auth.uid()
  FROM (SELECT DISTINCT user_id FROM unnest(p_user_ids) AS requested(user_id)) u;
END;
$$;

CREATE FUNCTION public.set_event_lead(p_event_id uuid, p_user_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  PERFORM eventrix_private.lock_admin_event(p_event_id);
  IF NOT EXISTS (
    SELECT 1 FROM public.event_staff s JOIN public.profiles p ON p.id = s.user_id
    WHERE s.event_id = p_event_id AND s.user_id = p_user_id
      AND s.staff_role IN ('organizer', 'lead_organizer') AND p.role = 'organizer'
  ) THEN
    RAISE EXCEPTION 'The lead must be an assigned organizer.' USING ERRCODE = '22023';
  END IF;
  UPDATE public.event_staff SET staff_role = 'organizer'
  WHERE event_id = p_event_id AND staff_role = 'lead_organizer' AND user_id <> p_user_id;
  UPDATE public.event_staff SET staff_role = 'lead_organizer'
  WHERE event_id = p_event_id AND user_id = p_user_id;
END;
$$;

CREATE FUNCTION public.remove_event_staff(p_event_id uuid, p_user_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  PERFORM eventrix_private.lock_admin_event(p_event_id);
  DELETE FROM public.event_staff WHERE event_id = p_event_id AND user_id = p_user_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Assignment not found.' USING ERRCODE = '22023'; END IF;
END;
$$;

CREATE FUNCTION public.list_event_staff(p_event_id uuid)
RETURNS TABLE (id uuid, user_id uuid, staff_role text, assigned_at timestamptz, full_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
BEGIN
  IF NOT eventrix_private.can_manage_event(p_event_id) THEN
    RAISE EXCEPTION 'Staff roster access denied.' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY SELECT s.id, s.user_id, s.staff_role, s.assigned_at, p.full_name
    FROM public.event_staff s JOIN public.profiles p ON p.id = s.user_id
    WHERE s.event_id = p_event_id ORDER BY s.assigned_at, s.id;
END;
$$;

-- Supabase may grant anon/authenticated EXECUTE directly through default ACLs.
-- Revoke those grants explicitly, including on trigger and private lock helpers.
REVOKE EXECUTE ON FUNCTION eventrix_private.is_admin(), eventrix_private.is_event_staff(uuid),
  eventrix_private.can_manage_event(uuid), eventrix_private.can_read_team(uuid),
  eventrix_private.has_event_registration(uuid), eventrix_private.derive_membership_event(),
  eventrix_private.sync_membership_event(), eventrix_private.guard_event_settings(),
  eventrix_private.lock_registration_event(uuid), eventrix_private.require_participant(),
  eventrix_private.confirm_registration(uuid, uuid, uuid), eventrix_private.lock_admin_event(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION eventrix_private.is_admin(), eventrix_private.is_event_staff(uuid),
  eventrix_private.can_manage_event(uuid), eventrix_private.can_read_team(uuid),
  eventrix_private.has_event_registration(uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.handle_new_user(), public.prevent_profile_role_self_change()
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.promote_participant_to_organizer(uuid),
  public.transition_event_status(uuid, text), public.register_individual_for_event(uuid),
  public.create_event_team(uuid, text), public.join_event_team(uuid, text),
  public.finalize_team_registration(uuid), public.cancel_individual_registration(uuid),
  public.remove_draft_team_member(uuid, uuid), public.assign_event_staff(uuid, uuid[], uuid),
  public.set_event_lead(uuid, uuid), public.remove_event_staff(uuid, uuid),
  public.list_event_staff(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.promote_participant_to_organizer(uuid),
  public.transition_event_status(uuid, text), public.register_individual_for_event(uuid),
  public.create_event_team(uuid, text), public.join_event_team(uuid, text),
  public.finalize_team_registration(uuid), public.cancel_individual_registration(uuid),
  public.remove_draft_team_member(uuid, uuid), public.assign_event_staff(uuid, uuid[], uuid),
  public.set_event_lead(uuid, uuid), public.remove_event_staff(uuid, uuid),
  public.list_event_staff(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
