-- Run in Supabase SQL Editor as the project owner. This transaction is read-only.
-- Contains catalog definitions and aggregate counts only. No application row values.
BEGIN READ ONLY;
SET LOCAL statement_timeout = '20s';

WITH catalog AS (
select 'table' kind,c.relname object,jsonb_build_object('rls',c.relrowsecurity,'force',c.relforcerowsecurity,'owner',pg_get_userbyid(c.relowner),'acl',c.relacl) details from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname in ('profiles','events','event_staff','registrations','teams','team_members','attendance','rounds','results','certificates')
union all select 'column',table_name,jsonb_build_object('name',column_name,'type',data_type,'nullable',is_nullable,'default',column_default) from information_schema.columns where table_schema='public' and table_name in ('profiles','events','event_staff','registrations','teams','team_members','attendance','rounds','results','certificates')
union all select 'constraint',c.relname,jsonb_build_object('name',co.conname,'definition',pg_get_constraintdef(co.oid),'validated',co.convalidated) from pg_constraint co join pg_class c on c.oid=co.conrelid join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname in ('profiles','events','event_staff','registrations','teams','team_members','attendance','rounds','results','certificates')
union all select 'index',tablename,jsonb_build_object('name',indexname,'definition',indexdef) from pg_indexes where schemaname='public' order by 1,2,3
), security AS (
select 'policy' kind,tablename object,to_jsonb(p) details from pg_policies p where schemaname='public'
union all select 'trigger',c.relname,jsonb_build_object('name',t.tgname,'definition',pg_get_triggerdef(t.oid),'enabled',t.tgenabled) from pg_trigger t join pg_class c on t.tgrelid=c.oid join pg_namespace n on n.oid=c.relnamespace where not t.tgisinternal and (n.nspname='public' or (n.nspname='auth' and c.relname='users'))
union all select 'routine',p.proname,jsonb_build_object('arguments',pg_get_function_identity_arguments(p.oid),'owner',pg_get_userbyid(p.proowner),'grant',p.proacl,'definer',p.prosecdef,'configuration',p.proconfig,'definition',case when p.proname in ('is_admin','is_event_staff','can_manage_event','handle_new_user','prevent_profile_role_self_change','promote_participant_to_organizer','transition_event_status','register_individual_for_event','create_event_team','join_event_team','finalize_team_registration','cancel_individual_registration') then pg_get_functiondef(p.oid) end) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.prokind='f' and not exists (select 1 from pg_depend d where d.classid='pg_proc'::regclass and d.objid=p.oid and d.deptype='e') order by 1,2,3
)
SELECT jsonb_build_object(
  'catalog', (SELECT jsonb_agg(to_jsonb(catalog)) FROM catalog),
  'security', (SELECT jsonb_agg(to_jsonb(security)) FROM security),
  'column_acl', (SELECT jsonb_agg(jsonb_build_object('table', c.relname, 'column', a.attname, 'acl', a.attacl))
     FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public' AND a.attnum > 0 AND NOT a.attisdropped AND a.attacl IS NOT NULL),
  'migration_table', to_regclass('supabase_migrations.schema_migrations'),
  'extensions', (SELECT jsonb_agg(jsonb_build_object('name', extname, 'version', extversion,
      'schema', extnamespace::regnamespace::text)) FROM pg_extension),
  'public_schema_acl', (SELECT nspacl FROM pg_namespace WHERE nspname = 'public'),
  'public_defaults', (SELECT jsonb_agg(jsonb_build_object('object_type', defaclobjtype, 'acl', defaclacl))
    FROM pg_default_acl WHERE defaclnamespace = 'public'::regnamespace)
) AS eventrix_catalog;

-- Run this next SELECT only if migration_table above is present, in its own
-- read-only transaction if needed. Historical SQL statement text is omitted.
-- SELECT version, name FROM supabase_migrations.schema_migrations ORDER BY version;

SELECT
  (SELECT count(*) FROM auth.users u WHERE NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = u.id)) AS missing_profiles,
  (SELECT jsonb_object_agg(status, n) FROM
    (SELECT status, count(*) AS n FROM public.registrations GROUP BY status) s) AS registration_statuses,
  (SELECT count(*) FROM (SELECT event_id, participant_id FROM public.registrations
    GROUP BY 1, 2 HAVING count(*) > 1) d) AS duplicate_registration_groups,
  (SELECT count(*) FROM (SELECT t.event_id, m.participant_id FROM public.team_members m
    JOIN public.teams t ON t.id = m.team_id WHERE t.status <> 'cancelled'
    GROUP BY 1, 2 HAVING count(*) > 1) d) AS duplicate_active_membership_groups,
  (SELECT count(*) FROM (SELECT event_id FROM public.event_staff WHERE staff_role = 'lead_organizer'
    GROUP BY 1 HAVING count(*) > 1) d) AS multiple_lead_events,
  (SELECT count(*) FROM public.event_staff s JOIN public.profiles p ON p.id = s.user_id
    WHERE p.role <> 'organizer') AS invalid_staff,
  (SELECT count(*) FROM public.events e WHERE e.capacity IS NULL OR e.capacity <
    (SELECT count(*) FROM public.registrations r WHERE r.event_id = e.id
      AND r.status IN ('registered', 'confirmed'))) AS capacity_review,
  (SELECT count(*) FROM public.registrations r JOIN public.teams t ON t.id = r.team_id
    WHERE t.event_id <> r.event_id) AS cross_event_team_registrations,
  (SELECT count(*) FROM public.registrations WHERE status IN ('registered', 'confirmed')
    AND (registration_ref IS NULL OR attendance_token IS NULL)) AS active_without_pass,
  (SELECT count(*) FROM public.teams t WHERE t.status <> 'cancelled' AND NOT EXISTS
    (SELECT 1 FROM public.team_members m WHERE m.team_id = t.id AND m.participant_id = t.leader_id)) AS missing_leader_membership,
  (SELECT count(*) FROM public.events e JOIN public.profiles p ON p.id = e.organizer_id
    WHERE p.role = 'organizer' AND NOT EXISTS
    (SELECT 1 FROM public.event_staff s WHERE s.event_id = e.id AND s.user_id = e.organizer_id)) AS owner_only_events;

COMMIT;
