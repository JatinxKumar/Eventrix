-- Apply after database_foundation.sql and evaluation_workflow.sql.
BEGIN;
SET LOCAL lock_timeout = '5s';

CREATE FUNCTION eventrix_private.issue_completed_event_certificates(p_event_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
  INSERT INTO public.certificates
    (registration_id, certificate_number, recipient_name, event_title, event_date, placement)
  SELECT r.id, gen_random_uuid(), p.full_name, e.title, e.start_date, (
    SELECT s.rank
    FROM public.results s
    JOIN public.rounds d ON d.id = s.round_id
    WHERE s.registration_id = r.id AND d.event_id = e.id AND s.published_at IS NOT NULL
    ORDER BY d.round_number DESC LIMIT 1
  )
  FROM public.events e
  JOIN public.registrations r ON r.event_id = e.id
  JOIN public.profiles p ON p.id = r.participant_id
  JOIN public.attendance a ON a.registration_id = r.id
  WHERE e.id = p_event_id AND e.status = 'completed'
    AND r.status = 'confirmed' AND a.checked_in_at IS NOT NULL
  ON CONFLICT (registration_id) DO NOTHING;
$$;

CREATE FUNCTION eventrix_private.issue_certificates_after_event_completion()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog
AS $$
BEGIN
  PERFORM eventrix_private.issue_completed_event_certificates(NEW.id);
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION eventrix_private.issue_completed_event_certificates(uuid),
  eventrix_private.issue_certificates_after_event_completion() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER eventrix_issue_certificates_on_completion
AFTER UPDATE OF status ON public.events
FOR EACH ROW
WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'completed')
EXECUTE FUNCTION eventrix_private.issue_certificates_after_event_completion();

-- Repair completed events with missing certificates using the same eligibility rules.
DO $$
DECLARE completed_event uuid;
BEGIN
  FOR completed_event IN SELECT id FROM public.events WHERE status = 'completed' LOOP
    PERFORM eventrix_private.issue_completed_event_certificates(completed_event);
  END LOOP;
END;
$$;
COMMIT;
