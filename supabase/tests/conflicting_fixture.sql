\set ON_ERROR_STOP on
SELECT current_database() LIKE 'eventrix_phase2_test%' AND inet_server_addr() = '127.0.0.1'::inet AS isolated \gset
\if :isolated
\else
  \echo 'Conflict fixtures are for a fresh isolated loopback database only.'
  SELECT 1 / 0;
\endif

-- Apply after isolated_bootstrap.sql. The proposed migration must then fail its
-- preflight, leaving both staff rows and the legacy registration unchanged.
INSERT INTO public.event_staff (event_id, user_id, staff_role)
VALUES ('10000000-0000-0000-0000-000000000001',
        '00000000-0000-0000-0000-000000000004', 'lead_organizer');
