\set ON_ERROR_STOP on
SELECT current_database() LIKE 'eventrix_phase2_test%' AND inet_server_addr() = '127.0.0.1'::inet AS isolated \gset
\if :isolated
\else
  \echo 'Authorization tests are for an isolated loopback database only.'
  SELECT 1 / 0;
\endif

BEGIN;
CREATE FUNCTION pg_temp.check_true(ok boolean, label text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL: %', label; END IF;
  RAISE NOTICE 'PASS: %', label;
END;
$$;
CREATE FUNCTION pg_temp.check_error(command text, expected_state text, label text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE command;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE <> expected_state THEN
      RAISE EXCEPTION 'FAIL: %. Expected %, got %: %', label, expected_state, SQLSTATE, SQLERRM;
    END IF;
    RAISE NOTICE 'PASS: %', label;
    RETURN;
  END;
  RAISE EXCEPTION 'FAIL: % unexpectedly succeeded', label;
END;
$$;

SELECT pg_temp.check_true(count(*) = 10 AND bool_and(c.relrowsecurity), 'RLS enabled on all ten app tables')
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relname IN ('profiles','events','event_staff','registrations','teams',
  'team_members','attendance','rounds','results','certificates');
SELECT pg_temp.check_true(count(*) = 1, 'legacy seat retains ID and receives a confirmed pass')
FROM public.registrations WHERE id = '20000000-0000-0000-0000-000000000001'
  AND status = 'confirmed' AND attendance_token IS NOT NULL AND registration_ref IS NOT NULL;

SET LOCAL ROLE anon;
SELECT pg_temp.check_true(count(*) = 5, 'anonymous sees published events only') FROM public.events;
SELECT pg_temp.check_error('SELECT * FROM public.profiles', '42501', 'anonymous cannot read profiles');
SELECT pg_temp.check_error('SELECT * FROM public.attendance', '42501', 'anonymous cannot read attendance');
SELECT pg_temp.check_error($q$SELECT public.register_individual_for_event('10000000-0000-0000-0000-000000000004')$q$,
  '42501', 'anonymous cannot execute registration');
RESET ROLE;

SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
SELECT pg_temp.check_true(count(*) = 8, 'admin sees all fixture profiles without recursion') FROM public.profiles;
SELECT pg_temp.check_error($q$UPDATE public.events SET status = 'published'
  WHERE id = '10000000-0000-0000-0000-000000000001'$q$, '42501', 'admin cannot directly publish');
SELECT pg_temp.check_error($q$UPDATE public.profiles SET role = 'admin'
  WHERE id = '00000000-0000-0000-0000-000000000005'$q$, '42501', 'admin cannot mint admin roles');
SELECT pg_temp.check_error($q$INSERT INTO public.events (organizer_id, title, start_date, end_date, registration_type, status)
  VALUES ('00000000-0000-0000-0000-000000000001','Bypass',now(),now(),'individual','published')$q$,
  '42501', 'admin cannot insert a published event directly');
INSERT INTO public.events (organizer_id, title, start_date, end_date, registration_type, status)
VALUES ('00000000-0000-0000-0000-000000000001','Admin draft',now(),now() + interval '1 day','individual','draft');
SELECT pg_temp.check_true(count(*) = 1, 'admin can create a draft')
FROM public.events WHERE title = 'Admin draft';
SELECT pg_temp.check_error($q$SELECT public.assign_event_staff('10000000-0000-0000-0000-000000000002',
  ARRAY['00000000-0000-0000-0000-000000000005']::uuid[])$q$, '22023', 'participant cannot be assigned as staff');
SELECT public.assign_event_staff('10000000-0000-0000-0000-000000000002',
  ARRAY['00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003']::uuid[],
  '00000000-0000-0000-0000-000000000003');
SELECT public.set_event_lead('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002');
SELECT pg_temp.check_true(count(*) = 1 AND bool_and(user_id = '00000000-0000-0000-0000-000000000002'),
  'admin changes the lead atomically') FROM public.list_event_staff('10000000-0000-0000-0000-000000000002')
WHERE staff_role = 'lead_organizer';
SELECT public.remove_event_staff('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000003');
SELECT pg_temp.check_true(count(*) = 1, 'admin removes an assignment by event and organizer')
FROM public.list_event_staff('10000000-0000-0000-0000-000000000002');
SELECT public.promote_participant_to_organizer('00000000-0000-0000-0000-000000000007');
SELECT pg_temp.check_true(count(*) = 1, 'admin promotes an existing participant')
FROM public.profiles WHERE id = '00000000-0000-0000-0000-000000000007' AND role = 'organizer';

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000003';
SELECT pg_temp.check_true(count(*) = 3 AND bool_and(full_name LIKE 'Fixture %'), 'assigned organizer roster is scoped and named')
FROM public.list_event_staff('10000000-0000-0000-0000-000000000001');
UPDATE public.events SET venue = 'Updated campus' WHERE id = '10000000-0000-0000-0000-000000000001';
SELECT pg_temp.check_true(venue = 'Updated campus', 'ordinary assigned organizer can update allowed settings')
FROM public.events WHERE id = '10000000-0000-0000-0000-000000000001';
SELECT pg_temp.check_error($q$SELECT public.transition_event_status('10000000-0000-0000-0000-000000000001','published')$q$,
  '42501', 'ordinary organizer cannot publish');
SELECT pg_temp.check_error($q$SELECT public.list_event_staff('10000000-0000-0000-0000-000000000002')$q$,
  '42501', 'organizer cannot see another event roster');

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000004';
SELECT pg_temp.check_true(count(*) = 0, 'unassigned organizer cannot see either draft')
FROM public.events WHERE status = 'draft';
WITH changed AS (
  UPDATE public.events SET venue = 'Forbidden' WHERE id = '10000000-0000-0000-0000-000000000004' RETURNING id
) SELECT pg_temp.check_true(count(*) = 0, 'unassigned organizer cannot edit a public event') FROM changed;
SELECT pg_temp.check_error($q$SELECT public.transition_event_status('10000000-0000-0000-0000-000000000001','published')$q$,
  '42501', 'unassigned organizer cannot publish');

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000008';
WITH changed AS (
  UPDATE public.events SET venue = 'Forbidden' WHERE id = '10000000-0000-0000-0000-000000000001' RETURNING id
) SELECT pg_temp.check_true(count(*) = 0, 'assigned judge cannot manage event settings') FROM changed;
SELECT pg_temp.check_error($q$SELECT public.transition_event_status('10000000-0000-0000-0000-000000000001','published')$q$,
  '42501', 'assigned judge cannot publish');

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000002';
SELECT pg_temp.check_error($q$SELECT public.transition_event_status('10000000-0000-0000-0000-000000000001','completed')$q$,
  '23514', 'lead cannot skip lifecycle steps');
SELECT public.transition_event_status('10000000-0000-0000-0000-000000000001','published');
SELECT public.transition_event_status('10000000-0000-0000-0000-000000000001','ongoing');
SELECT public.transition_event_status('10000000-0000-0000-0000-000000000001','completed');
SELECT pg_temp.check_true(status = 'completed', 'lead publishes, starts and completes in order')
FROM public.events WHERE id = '10000000-0000-0000-0000-000000000001';
SELECT pg_temp.check_error($q$SELECT public.list_event_staff('10000000-0000-0000-0000-000000000007')$q$,
  '42501', 'lead cannot see an unrelated event roster');

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SELECT pg_temp.check_true(count(*) = 1, 'participant profile visibility is self-only') FROM public.profiles;
UPDATE public.profiles SET full_name = 'Updated fixture' WHERE id = auth.uid();
SELECT pg_temp.check_true(full_name = 'Updated fixture', 'participant can edit own name')
FROM public.profiles WHERE id = auth.uid();
SELECT pg_temp.check_error('UPDATE public.profiles SET role = ''admin'' WHERE id = auth.uid()',
  '42501', 'participant cannot change own role');
SELECT pg_temp.check_error($q$SELECT public.promote_participant_to_organizer('00000000-0000-0000-0000-000000000005')$q$,
  '42501', 'participant cannot invoke a role change');
SELECT pg_temp.check_error($q$INSERT INTO public.registrations (event_id, participant_id)
  VALUES ('10000000-0000-0000-0000-000000000004', auth.uid())$q$,
  '42501', 'participant cannot bypass registration RPC');
SELECT public.register_individual_for_event('10000000-0000-0000-0000-000000000004') AS registration_id \gset
SELECT public.cancel_individual_registration(:'registration_id');
SELECT pg_temp.check_true(status = 'cancelled' AND attendance_token IS NULL, 'cancellation revokes pass token')
FROM public.registrations WHERE id = :'registration_id';
SELECT pg_temp.check_true(
  public.register_individual_for_event('10000000-0000-0000-0000-000000000004') = :'registration_id',
  're-registration reuses the original ID');
SELECT public.create_event_team('10000000-0000-0000-0000-000000000005','Fixture team') AS team_id \gset
SELECT invite_code FROM public.teams WHERE id = :'team_id' \gset
SELECT pg_temp.check_true(count(*) = 1, 'leader reads membership without recursion')
FROM public.team_members WHERE team_id = :'team_id';

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000006';
SELECT pg_temp.check_true(count(*) = 0, 'unrelated participant sees no team') FROM public.teams WHERE id = :'team_id';
SELECT pg_temp.check_true(count(*) = 0, 'unrelated participant sees no pass')
FROM public.registrations WHERE id = :'registration_id';
SELECT pg_temp.check_error(format('SELECT public.cancel_individual_registration(%L)', :'registration_id'),
  '42501', 'unrelated participant cannot cancel another pass');
SELECT pg_temp.check_error($q$SELECT public.register_individual_for_event('10000000-0000-0000-0000-000000000003')$q$,
  '23514', 'legacy occupied seat contributes to capacity');
SELECT pg_temp.check_error(format('SELECT public.join_event_team(%L, %L)',
  '10000000-0000-0000-0000-000000000006', :'invite_code'), '23514', 'invite is scoped to its event');
SELECT pg_temp.check_true(public.join_event_team('10000000-0000-0000-0000-000000000005', :'invite_code') = :'team_id',
  'participant joins the intended team by invite');
SELECT pg_temp.check_true(count(*) = 2, 'joined member reads both roster rows')
FROM public.team_members WHERE team_id = :'team_id';
SELECT pg_temp.check_error(format('SELECT public.finalize_team_registration(%L)', :'team_id'),
  '42501', 'member cannot finalize as leader');

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SELECT public.finalize_team_registration(:'team_id');
SELECT pg_temp.check_true(count(*) = 1, 'leader receives own confirmed team registration')
FROM public.registrations WHERE team_id = :'team_id' AND status = 'confirmed';
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000006';
SELECT pg_temp.check_true(count(*) = 1, 'member receives own confirmed team registration')
FROM public.registrations WHERE team_id = :'team_id' AND status = 'confirmed';
SELECT pg_temp.check_error(format('SELECT public.remove_draft_team_member(%L,%L)', :'team_id', auth.uid()),
  '23514', 'confirmed membership cannot be removed');

SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
SELECT public.transition_event_status('10000000-0000-0000-0000-000000000004','cancelled');
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SELECT pg_temp.check_true(count(*) = 1, 'registered participant retains cancelled event context')
FROM public.events WHERE id = '10000000-0000-0000-0000-000000000004';
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000006';
SELECT pg_temp.check_true(count(*) = 0, 'unrelated participant cannot open cancelled event')
FROM public.events WHERE id = '10000000-0000-0000-0000-000000000004';
ROLLBACK;
