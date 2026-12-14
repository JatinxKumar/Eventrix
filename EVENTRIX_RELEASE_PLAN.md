# Eventrix production release plan

## Migration and preconditions

Apply the reviewed [database_foundation.sql](supabase/proposed/database_foundation.sql) only after staging and explicit production approval. Reserve one unused migration version with the Supabase CLI and promote this exact proposal to that version. The four archived files share a historical version and must stay out of the active migration sequence. The prior hosted inspection found a populated schema, empty migration history, ten RLS-enabled application tables, and three confirmed registrations. Recheck immediately before deployment using the [read-only inspection SQL](supabase/inspection/hosted_schema.sql).

Confirm `team_members.participant_id`, both staff profile foreign keys, existing trigger and function signatures, expected function/table ownership, RLS policies, effective grants, and the unique registration key. Require zero duplicate active memberships, competing leads, invalid staff, cross-event registrations, missing active leaders, owner-only assignments requiring reconciliation, and over-capacity events. Review any conflicting rows with the data owner. The candidate rolls back on failed preflight and preserves existing IDs, rows and registration dates. Legacy registered seats are confirmed and missing pass fields are filled.

Before the change, verify a recoverable Supabase backup or PITR point and rehearse restoration to an isolated environment. Capture a restricted logical backup and schema/policy inventory, including Auth/profile dependencies and migration history, using approved tooling. Record row counts and the deployment identifier. Keep credentials and backup contents out of the repository.

## Cutover

The hosted PostgreSQL 17 preflight found the `postgres`-owned `eventrix_private` schema and its `is_team_member(uuid)` helper. It grants schema usage and helper execution to `authenticated`, and the legacy team-select policy references it. The foundation SQL reuses the schema, preserves this helper and its grants, and moves the three legacy public authorization helpers in place so existing policy references survive. If the expected public signatures are absent or a private destination signature already exists, stop and inspect the hosted state before applying.

In the Supabase Dashboard for Eventrix, open Database → Backups. Record the completed backup timestamp or confirm that the PITR window covers an immediate pre-cutover timestamp. Verify recoverability by restoring to an isolated destination when available. If managed backup is unavailable, use the approved PostgreSQL connection to capture an encrypted logical backup and verify it using a disposable database before cutover. Include Auth data and any Storage objects required for recovery. Keep credentials and backup contents outside the repository. Await explicit approval before applying either file.

For the evaluation release, apply [database_foundation.sql](supabase/proposed/database_foundation.sql) first and [evaluation_workflow.sql](supabase/proposed/evaluation_workflow.sql) second. Reserve a distinct migration version for each. Review duplicate attendance, round, score and certificate records before creating the unique indexes. The second migration supplies the guarded empty-draft deletion RPC. Enable Google in Supabase Auth, configure the Supabase OAuth callback in Google Cloud, and allowlist the exact deployed and localhost /auth/callback and /reset-password URLs in Supabase. Verify real Google consent and recovery email in both environments.

This order assumes neither candidate has already been applied. If an older version of the evaluation SQL is already installed in an environment, prepare an additive upgrade from that version instead of rerunning the candidate. For automatic advancement, create the next round before publishing the current round and set a qualifying-place limit, minimum score, or both. The place limit counts a team as one entry. At a tied cutoff the stored competitor ID breaks the tie consistently. Verify scanner behavior over HTTPS or localhost with camera permission, both with and without native QR detection, and open a downloaded certificate PDF to check its contents.

1. Stage the proposed SQL and this frontend together on isolated PostgreSQL 17 and PostgREST. Verify role access with real sessions and confirm the explicit staff-profile embed resolves.
2. Build and prepare the frontend deployment. Pause writes during the cutover so old browser sessions cannot submit against changing contracts.
3. Apply the SQL transaction first. Wait for PostgREST schema reload and verify the RPCs are exposed. Promote the prepared frontend and ask active users to reload their sessions.
4. Verify both allowed and denied operations, then reopen writes.

Publish, cancel, normal settings edits, registration, finalization and profile operations use contracts already present on the inspected schema. Their hardened behavior takes effect with the migration. Staff assignment, unassignment, lead switching, organizer roster and draft membership removal require RPCs introduced by this migration. Their write paths deliberately have no direct table fallback. The previous UI's direct status and staffing writes fail after SQL cutover. Direct draft deletion is denied after cutover and should be removed from evaluation scope. Staff and team views can still encounter the hosted baseline's relationship or RLS limitations before cutover.

The migration uses transactional table locks, index builds and backfills with a five-second lock timeout. Long-running work can cause a clean rollback. Keep the maintenance window open until verification passes. Hosted PostgreSQL 17 and PostgREST validation require a confirmed isolated staging target. The connected project is production and no paid infrastructure is authorized.

## Post-migration checks

Run the hosted inspection again and compare counts and IDs with the backup inventory. Execute the following as read-only catalog checks and expect all flags to be true.

```sql
select
  not has_column_privilege('authenticated','public.events','status','UPDATE') as event_status_protected,
  not has_column_privilege('authenticated','public.profiles','role','UPDATE') as profile_role_protected,
  not has_function_privilege('anon','public.transition_event_status(uuid,text)','EXECUTE') as anonymous_transition_denied,
  has_function_privilege('authenticated','public.assign_event_staff(uuid,uuid[],uuid)','EXECUTE') as staff_rpc_available,
  to_regclass('public.team_members_one_active_team_per_event') is not null as membership_constraint_available;

select status, count(*) from public.registrations group by status order by status;
select event_id from public.event_staff
where staff_role = 'lead_organizer' group by event_id having count(*) > 1;
```

On staging, exercise admin draft → lead assignment → publish → individual/team registration → confirmation and cancellation, plus ordinary organizer and unrelated participant denials. In production, use the least invasive smoke checks and agreed test records. Verify successful mutations by reloading the resulting state, including lead changes and cancellation. Check Supabase/Vercel logs for policy recursion, missing RPCs and PostgREST join or privilege errors.

## Recovery and blockers

If the transaction fails, inspect the error and keep the previous deployment in place. If frontend promotion fails after the SQL commits, keep writes paused and repair forward with a compatible frontend. Rolling back only the frontend restores calls that the new grants intentionally reject. Use the pre-change schema and backup to plan any database rollback on an isolated restored copy first. Reconcile any writes made after deployment before restoring or replaying them. Do not replay the archived legacy files or restore broad browser grants as a shortcut.

Production readiness requires a staging pass using real PostgREST and Auth, an approved backup and rollback window, and a coordinated deployment. The Phase 2 local PostgreSQL fixture is useful for SQL authorization and concurrency coverage and does not substitute for staging.
