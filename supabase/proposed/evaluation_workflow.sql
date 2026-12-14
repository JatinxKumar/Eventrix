BEGIN;
SET LOCAL lock_timeout = '5s';
CREATE UNIQUE INDEX evaluation_attendance_registration ON public.attendance(registration_id);
CREATE UNIQUE INDEX evaluation_round_number ON public.rounds(event_id, round_number);
CREATE UNIQUE INDEX evaluation_result_entry ON public.results(round_id, registration_id);
CREATE UNIQUE INDEX evaluation_certificate_entry ON public.certificates(registration_id);
ALTER TABLE public.rounds ADD COLUMN max_marks numeric NOT NULL DEFAULT 100 CHECK (max_marks > 0),
  ADD COLUMN scheduled_at timestamptz,
  ADD COLUMN qualification_limit integer CHECK (qualification_limit > 0),
  ADD COLUMN qualification_min_score numeric CHECK (qualification_min_score >= 0 AND qualification_min_score <= max_marks);
ALTER TABLE public.certificates ADD COLUMN recipient_name text, ADD COLUMN event_title text,
  ADD COLUMN event_date timestamptz, ADD COLUMN placement bigint;

CREATE FUNCTION public.evaluation_event(event_key uuid, operation text, payload jsonb DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE
  ev public.events%ROWTYPE;
  rd public.rounds%ROWTYPE;
  entry public.registrations%ROWTYPE;
  entry_id uuid := nullif(payload->>'registration_id','')::uuid;
  selected_round uuid := nullif(payload->>'round_id','')::uuid;
  score_value numeric;
  qualifying_limit integer;
  qualifying_score numeric;
  next_round uuid;
  lookup text;
BEGIN
  IF NOT eventrix_private.can_manage_event(event_key) THEN
    RAISE EXCEPTION 'Event access denied' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO STRICT ev FROM public.events WHERE id = event_key FOR UPDATE;
  IF NOT eventrix_private.can_manage_event(event_key) THEN
    RAISE EXCEPTION 'Event access denied' USING ERRCODE = '42501';
  END IF;
  IF operation = 'read' THEN
    RETURN jsonb_build_object(
      'entries', coalesce((SELECT jsonb_agg(jsonb_build_object('id',r.id,'name',p.full_name,
        'reference',r.registration_ref,'team',t.name,'checked_in',a.checked_in_at,'certificate',c.certificate_number)
        ORDER BY p.full_name) FROM public.registrations r JOIN public.profiles p ON p.id=r.participant_id
        LEFT JOIN public.teams t ON t.id=r.team_id LEFT JOIN public.attendance a ON a.registration_id=r.id
        LEFT JOIN public.certificates c ON c.registration_id=r.id WHERE r.event_id=event_key AND r.status='confirmed'), '[]'),
      'rounds', coalesce((SELECT jsonb_agg(to_jsonb(d) ORDER BY d.round_number)
        FROM public.rounds d WHERE d.event_id=event_key),'[]'),
      'scores', coalesce((SELECT jsonb_agg(to_jsonb(s)) FROM public.results s JOIN public.rounds d
        ON d.id=s.round_id WHERE d.event_id=event_key),'[]'));
  END IF;
  IF ev.status NOT IN ('published','ongoing','completed') THEN RAISE EXCEPTION 'Event is not active'; END IF;
  CASE operation
    WHEN 'check_in' THEN
      IF ev.status = 'completed' THEN RAISE EXCEPTION 'Check-in has closed'; END IF;
      lookup := trim(payload->>'code');
      IF coalesce(lookup,'') = '' THEN RAISE EXCEPTION 'Enter a pass or reference'; END IF;
      SELECT * INTO entry FROM public.registrations r WHERE r.event_id=event_key AND r.status='confirmed'
        AND (r.attendance_token=lookup OR r.registration_ref=upper(lookup)) FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'No valid pass for this event'; END IF;
      INSERT INTO public.attendance(registration_id,qr_token,checked_in_at,checked_in_by)
      VALUES(entry.id,gen_random_uuid(),clock_timestamp(),auth.uid())
      ON CONFLICT(registration_id) DO UPDATE SET checked_in_at=excluded.checked_in_at,
        checked_in_by=excluded.checked_in_by WHERE attendance.checked_in_at IS NULL;
      IF NOT FOUND THEN RAISE EXCEPTION 'Participant already checked in'; END IF;
    WHEN 'round' THEN
      score_value := (payload->>'max_marks')::numeric;
      qualifying_limit := nullif(payload->>'qualification_limit','')::integer;
      qualifying_score := nullif(payload->>'qualification_min_score','')::numeric;
      IF coalesce(trim(payload->>'title'),'') = '' OR score_value IS NULL OR NOT (score_value BETWEEN 1 AND 100000)
      THEN RAISE EXCEPTION 'A title and valid maximum marks are required'; END IF;
      IF selected_round IS NULL THEN
        INSERT INTO public.rounds(event_id,title,description,round_number,max_marks,scheduled_at,qualification_limit,qualification_min_score)
        SELECT event_key, trim(payload->>'title'),payload->>'description',coalesce(max(d.round_number),0)+1,
          score_value,(payload->>'scheduled_at')::timestamptz,qualifying_limit,qualifying_score
          FROM public.rounds d WHERE d.event_id=event_key;
      ELSE
        UPDATE public.rounds d SET title=trim(payload->>'title'),description=payload->>'description',
          max_marks=score_value,scheduled_at=(payload->>'scheduled_at')::timestamptz,
          qualification_limit=qualifying_limit,qualification_min_score=qualifying_score
        WHERE d.id=selected_round AND d.event_id=event_key AND d.status<>'completed'
          AND NOT EXISTS(SELECT 1 FROM public.results s WHERE s.round_id=d.id AND s.score>score_value);
        IF NOT FOUND THEN RAISE EXCEPTION 'Round cannot be edited'; END IF;
      END IF;
    WHEN 'entry', 'score', 'publish' THEN
      SELECT * INTO rd FROM public.rounds d WHERE d.id=selected_round AND d.event_id=event_key;
      IF NOT FOUND OR rd.status='completed' THEN RAISE EXCEPTION 'Select an unpublished round for this event'; END IF;
      IF operation='publish' THEN
        IF NOT EXISTS(SELECT 1 FROM public.results s WHERE s.round_id=rd.id AND s.score IS NOT NULL)
          OR EXISTS(SELECT 1 FROM public.results s WHERE s.round_id=rd.id AND s.score IS NULL)
        THEN RAISE EXCEPTION 'Score every assigned entry before publishing'; END IF;
        WITH ranks AS (SELECT id,dense_rank() OVER(ORDER BY score DESC) position
          FROM public.results s WHERE s.round_id=rd.id)
        UPDATE public.results s SET rank=ranks.position,published_at=now() FROM ranks WHERE s.id=ranks.id;
        IF rd.qualification_limit IS NOT NULL OR rd.qualification_min_score IS NOT NULL THEN
          SELECT d.id INTO next_round FROM public.rounds d
          WHERE d.event_id=event_key AND d.round_number=rd.round_number+1 AND d.status='upcoming';
          IF NOT FOUND THEN RAISE EXCEPTION 'Create the next round before publishing qualification'; END IF;
          WITH candidates AS (
            SELECT coalesce(r.team_id,r.id) AS competitor, min(s.rank) AS position, max(s.score) AS marks
            FROM public.results s JOIN public.registrations r ON r.id=s.registration_id
            WHERE s.round_id=rd.id AND r.event_id=event_key AND r.status='confirmed'
              AND s.score >= coalesce(rd.qualification_min_score,0)
            GROUP BY coalesce(r.team_id,r.id)
            ORDER BY position,marks DESC,competitor
            LIMIT rd.qualification_limit
          )
          INSERT INTO public.results(round_id,registration_id)
          SELECT next_round,r.id FROM candidates c JOIN public.registrations r
            ON coalesce(r.team_id,r.id)=c.competitor
          WHERE r.event_id=event_key AND r.status='confirmed'
          ON CONFLICT DO NOTHING;
        END IF;
        UPDATE public.rounds SET status='completed' WHERE id=rd.id;
      ELSE
        IF NOT EXISTS(SELECT 1 FROM public.registrations r WHERE r.id=entry_id
          AND r.event_id=event_key AND r.status='confirmed') THEN RAISE EXCEPTION 'Invalid registration'; END IF;
        score_value := (payload->>'score')::numeric;
        IF operation='score' AND (score_value IS NULL OR NOT (score_value BETWEEN 0 AND rd.max_marks))
        THEN RAISE EXCEPTION 'Score is outside the round limits'; END IF;
        IF operation='entry' THEN
          INSERT INTO public.results(round_id,registration_id)
          SELECT rd.id,r.id FROM public.registrations r
          JOIN public.registrations chosen ON chosen.id=entry_id
          WHERE r.event_id=event_key AND r.status='confirmed'
            AND (r.id=entry_id OR r.team_id=chosen.team_id)
          ON CONFLICT DO NOTHING;
          IF NOT FOUND THEN RAISE EXCEPTION 'Entry is already assigned'; END IF;
        ELSE
          INSERT INTO public.results(round_id,registration_id,score,feedback)
          SELECT rd.id,r.id,score_value,payload->>'feedback' FROM public.registrations r
          JOIN public.registrations chosen ON chosen.id=entry_id
          WHERE r.event_id=event_key AND r.status='confirmed'
            AND (r.id=entry_id OR r.team_id=chosen.team_id)
          ON CONFLICT (round_id, registration_id) DO UPDATE SET score=excluded.score,feedback=excluded.feedback;
        END IF;
      END IF;
    WHEN 'issue' THEN
      INSERT INTO public.certificates(registration_id,certificate_number,recipient_name,event_title,event_date,placement)
      SELECT r.id,gen_random_uuid(),p.full_name,ev.title,ev.start_date,(
        SELECT s.rank FROM public.results s JOIN public.rounds d ON d.id=s.round_id
        WHERE s.registration_id=r.id AND s.published_at IS NOT NULL
        ORDER BY d.round_number DESC LIMIT 1)
      FROM public.registrations r JOIN public.profiles p ON p.id=r.participant_id
      JOIN public.attendance a ON a.registration_id=r.id
      WHERE r.event_id=event_key AND r.status='confirmed' AND a.checked_in_at IS NOT NULL
      ON CONFLICT(registration_id) DO NOTHING;
      IF NOT FOUND THEN RAISE EXCEPTION 'No new eligible certificates'; END IF;
    ELSE RAISE EXCEPTION 'Unknown event operation';
  END CASE;
  RETURN jsonb_build_object('updated',true);
END;
$$;

CREATE FUNCTION public.evaluation_public(event_key uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
  SELECT jsonb_build_object('rounds',coalesce((SELECT jsonb_agg(jsonb_build_object('title',d.title,
    'id',d.id,'scheduled_at',d.scheduled_at,'max_marks',d.max_marks) ORDER BY d.round_number)
    FROM public.rounds d WHERE d.event_id=event_key),'[]'), 'scores',coalesce((
    SELECT jsonb_agg(jsonb_build_object('round_id',b.round_id,'name',b.display_name,
      'rank',b.rank,'score',b.score) ORDER BY b.round_number,b.rank)
    FROM (
      SELECT DISTINCT d.round_number,s.round_id,coalesce(t.id,r.id) entry_key,
        coalesce(t.name,p.full_name) display_name,s.rank,s.score
      FROM public.results s JOIN public.rounds d ON d.id=s.round_id
      JOIN public.registrations r ON r.id=s.registration_id AND r.event_id=d.event_id
      JOIN public.profiles p ON p.id=r.participant_id LEFT JOIN public.teams t ON t.id=r.team_id
      WHERE d.event_id=event_key AND s.published_at IS NOT NULL AND r.status='confirmed'
    ) b),'[]'), 'qualified_rounds',coalesce((
    SELECT jsonb_agg(DISTINCT s.round_id) FROM public.results s
    JOIN public.rounds d ON d.id=s.round_id
    JOIN public.registrations r ON r.id=s.registration_id AND r.event_id=d.event_id
    WHERE d.event_id=event_key AND d.round_number>1 AND r.participant_id=auth.uid()
      AND r.status='confirmed'
  ),'[]'))
  FROM public.events e WHERE e.id=event_key AND e.status IN ('published','ongoing','completed');
$$;

CREATE FUNCTION public.verify_event_certificate(certificate_key uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $$
 SELECT jsonb_build_object('name',recipient_name,'event',event_title,'date',event_date,
   'placement',placement,'number',certificate_number)
 FROM public.certificates WHERE certificate_number=certificate_key AND recipient_name IS NOT NULL;
$$;
CREATE FUNCTION public.delete_empty_event_draft(p_event_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
DECLARE current_status text;
BEGIN
  IF NOT eventrix_private.is_admin() THEN RAISE EXCEPTION 'Admin required' USING ERRCODE='42501'; END IF;
  SELECT status INTO current_status FROM public.events WHERE id=p_event_id FOR UPDATE;
  IF current_status IS DISTINCT FROM 'draft'
    OR EXISTS(SELECT 1 FROM public.registrations WHERE event_id=p_event_id)
    OR EXISTS(SELECT 1 FROM public.teams WHERE event_id=p_event_id)
    OR EXISTS(SELECT 1 FROM public.rounds WHERE event_id=p_event_id)
    OR EXISTS(SELECT 1 FROM public.event_staff WHERE event_id=p_event_id)
  THEN RAISE EXCEPTION 'Only an empty draft with no assignments can be deleted'; END IF;
  DELETE FROM public.events WHERE id=p_event_id AND status='draft';
  IF NOT FOUND THEN RAISE EXCEPTION 'Draft unavailable'; END IF;
END;
$$;
CREATE FUNCTION public.admin_event_analytics()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog AS $$
BEGIN
  IF NOT eventrix_private.is_admin() THEN RAISE EXCEPTION 'Admin required' USING ERRCODE='42501'; END IF;
  RETURN jsonb_build_object(
    'events', coalesce((SELECT jsonb_agg(to_jsonb(summary) ORDER BY summary.title) FROM (
      SELECT e.id,e.title,e.status,
        (SELECT count(*) FROM public.registrations r WHERE r.event_id=e.id AND r.status='confirmed') AS registered,
        (SELECT count(*) FROM public.attendance a JOIN public.registrations r ON r.id=a.registration_id
          WHERE r.event_id=e.id AND r.status='confirmed' AND a.checked_in_at IS NOT NULL) AS attended,
        (SELECT count(*) FROM public.certificates c JOIN public.registrations r ON r.id=c.registration_id
          WHERE r.event_id=e.id) AS certificates
      FROM public.events e
    ) summary),'[]'),
    'categories',coalesce((SELECT jsonb_agg(to_jsonb(category_counts) ORDER BY category_counts.label) FROM (
      SELECT coalesce(nullif(category,''),'Uncategorized') AS label,count(*) AS total
      FROM public.events GROUP BY 1
    ) category_counts),'[]'),
    'trend',coalesce((SELECT jsonb_agg(to_jsonb(daily) ORDER BY daily.label) FROM (
      SELECT day::date::text AS label,count(r.id) AS total
      FROM generate_series(current_date-29,current_date,interval '1 day') day
      LEFT JOIN public.registrations r ON r.registered_at>=day AND r.registered_at<day+interval '1 day'
      GROUP BY day
    ) daily),'[]'));
END;
$$;
REVOKE ALL ON FUNCTION public.admin_event_analytics() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.admin_event_analytics() TO authenticated;
REVOKE ALL ON FUNCTION public.evaluation_event(uuid,text,jsonb),public.evaluation_public(uuid),
  public.verify_event_certificate(uuid),public.delete_empty_event_draft(uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.evaluation_event(uuid,text,jsonb),public.delete_empty_event_draft(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.evaluation_public(uuid),public.verify_event_certificate(uuid) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;

