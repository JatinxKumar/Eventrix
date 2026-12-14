\set ON_ERROR_STOP on
SELECT current_database() LIKE 'eventrix_phase2_test%' AND inet_server_addr() = '127.0.0.1'::inet AS isolated \gset
\if :isolated
\else
  SELECT 1 / 0;
\endif
BEGIN;
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SELECT public.register_individual_for_event('10000000-0000-0000-0000-000000000004') AS entry \gset
SELECT attendance_token AS pass FROM public.registrations WHERE id=:'entry' \gset
DO $$
BEGIN
  PERFORM public.evaluation_event('10000000-0000-0000-0000-000000000004','issue');
  RAISE EXCEPTION 'Participant was allowed to issue certificates';
EXCEPTION WHEN insufficient_privilege THEN NULL;
END;
$$;
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
SELECT public.assign_event_staff('10000000-0000-0000-0000-000000000004',
  ARRAY['00000000-0000-0000-0000-000000000002']::uuid[],
  '00000000-0000-0000-0000-000000000002');
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000002';
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000004','check_in',jsonb_build_object('code',:'pass'));
DO $$
DECLARE token text;
BEGIN
  SELECT r.attendance_token INTO token FROM public.registrations r
    JOIN public.attendance a ON a.registration_id=r.id
    WHERE r.event_id='10000000-0000-0000-0000-000000000004';
  BEGIN
    PERFORM public.evaluation_event('10000000-0000-0000-0000-000000000004','check_in',jsonb_build_object('code',token));
    RAISE EXCEPTION 'Duplicate check-in succeeded';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Participant already checked in' THEN RAISE; END IF;
  END;
END;
$$;
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000004','round','{"title":"Qualifier","max_marks":50,"qualification_limit":1,"qualification_min_score":40}');
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000004','round','{"title":"Final","max_marks":50}');
SELECT id AS round FROM public.rounds WHERE event_id='10000000-0000-0000-0000-000000000004' AND round_number=1 \gset
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000004','score',
  jsonb_build_object('round_id',:'round','registration_id',:'entry','score',48));
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000004','publish',jsonb_build_object('round_id',:'round'));
SELECT EXISTS(SELECT 1 FROM public.results s JOIN public.rounds d ON d.id=s.round_id
  WHERE d.event_id='10000000-0000-0000-0000-000000000004' AND d.round_number=2 AND s.registration_id=:'entry') AS qualified \gset
\if :qualified
  \echo PASS: ranked entry qualifies automatically
\else
  SELECT 1 / 0;
\endif
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000004','issue');
SELECT certificate_number AS certificate FROM public.certificates WHERE registration_id=:'entry' \gset
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
SELECT (jsonb_array_length(public.admin_event_analytics()->'trend')=30
  AND EXISTS(SELECT 1 FROM jsonb_array_elements(public.admin_event_analytics()->'events') e
    WHERE e->>'id'='10000000-0000-0000-0000-000000000004' AND e->>'attended'='1' AND e->>'certificates'='1')) AS metrics \gset
\if :metrics
  \echo PASS: admin analytics reflect event check-in and issuance
\else
  SELECT 1 / 0;
\endif
RESET ROLE;
SET LOCAL ROLE anon;
SELECT (public.evaluation_public('10000000-0000-0000-0000-000000000004')->'scores'->0->>'rank' = '1'
  AND public.verify_event_certificate(:'certificate')->>'placement' = '1') AS verified \gset
\if :verified
  \echo PASS: participant enrollment, organizer check-in, score publication and public certificate verification
\else
  SELECT 1 / 0;
\endif
RESET ROLE;
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SELECT public.create_event_team('10000000-0000-0000-0000-000000000005','Team Qualified') AS team \gset
SELECT invite_code AS invite FROM public.teams WHERE id=:'team' \gset
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000006';
SELECT public.join_event_team('10000000-0000-0000-0000-000000000005',:'invite');
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000005';
SELECT public.finalize_team_registration(:'team');
SELECT id AS team_entry FROM public.registrations WHERE team_id=:'team' AND participant_id=auth.uid() \gset
SET LOCAL request.jwt.claim.sub = '00000000-0000-0000-0000-000000000001';
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000005','round','{"title":"Qualifier","max_marks":50,"qualification_limit":1}');
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000005','round','{"title":"Final","max_marks":50}');
SELECT id AS team_round FROM public.rounds WHERE event_id='10000000-0000-0000-0000-000000000005' AND round_number=1 \gset
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000005','score',jsonb_build_object('round_id',:'team_round','registration_id',:'team_entry','score',48));
SELECT public.evaluation_event('10000000-0000-0000-0000-000000000005','publish',jsonb_build_object('round_id',:'team_round'));
SELECT (count(*)=2 AND jsonb_array_length(public.evaluation_public('10000000-0000-0000-0000-000000000005')->'scores')=1) AS team_qualified
FROM public.results s JOIN public.rounds d ON d.id=s.round_id
JOIN public.registrations r ON r.id=s.registration_id
WHERE d.event_id='10000000-0000-0000-0000-000000000005' AND d.round_number=2 AND r.team_id=:'team' \gset
\if :team_qualified
  \echo PASS: team scores once on leaderboard and both members qualify
\else
  SELECT 1 / 0;
\endif
ROLLBACK;
