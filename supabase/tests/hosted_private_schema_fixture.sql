\set ON_ERROR_STOP on
SELECT current_database() LIKE 'eventrix_phase2_test%' AND inet_server_addr() = '127.0.0.1'::inet AS isolated \gset
\if :isolated
\else
  SELECT 1 / 0;
\endif

CREATE SCHEMA eventrix_private;
REVOKE ALL ON SCHEMA eventrix_private FROM PUBLIC;
GRANT USAGE ON SCHEMA eventrix_private TO authenticated;
CREATE FUNCTION eventrix_private.is_team_member(p_team_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.team_members tm
    WHERE tm.team_id = p_team_id AND tm.participant_id = auth.uid()
  );
$$;
REVOKE EXECUTE ON FUNCTION eventrix_private.is_team_member(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION eventrix_private.is_team_member(uuid) TO authenticated;

ALTER POLICY team_select_member_or_leader ON public.teams
  USING (leader_id = (SELECT auth.uid()) OR eventrix_private.is_team_member(id));
