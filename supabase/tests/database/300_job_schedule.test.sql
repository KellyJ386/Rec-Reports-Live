-- ADR-0007: the background job installer (20261207000100; fifth job rec-reports-checklists since 20261208000100; sixth job rec-reports-coverage since 20261211000100; seventh job rec-reports-maintenance, hourly, since 20261212000100; eighth job rec-reports-time-clock since 20261213000100; ninth to eleventh, daily, rec-reports-retention, rec-reports-records and rec-reports-report-emails since 20261222000600).
-- ADR-0007: the background job installer (20261207000100; fifth job rec-reports-checklists since 20261208000100; sixth job rec-reports-coverage since 20261211000100; seventh job rec-reports-maintenance, hourly, since 20261212000100; eighth job rec-reports-time-clock since 20261213000100; ninth job rec-reports-schedule-imports, hourly, since 20261224000100).
-- ADR-0007: the background job installer (20261207000100; fifth job rec-reports-checklists since 20261208000100; sixth job rec-reports-coverage since 20261211000100; seventh job rec-reports-maintenance, hourly, since 20261212000100; eighth job rec-reports-time-clock since 20261213000100; ninth job rec-reports-billing, daily, since 20261223000100).
-- The test databases have no pg_cron, pg_net or Vault, so this checks the refusals and the
-- grants. The installer's happy path runs once on the hosted project, by hand.
begin;
create extension if not exists pgtap with schema extensions;
select plan(14);

select has_function('private', 'install_job_schedule', array[]::text[], 'the installer exists');
select is((select prosecdef from pg_proc where oid = 'private.install_job_schedule()'::regprocedure), false,
  'it runs with the caller''s rights (security invoker), so only a role that can already schedule jobs can use it');
select ok(not has_function_privilege('anon', 'private.install_job_schedule()', 'execute'), 'anon cannot run it');
select ok(not has_function_privilege('authenticated', 'private.install_job_schedule()', 'execute'), 'a signed-in user cannot run it');
select ok(not has_function_privilege('service_role', 'private.install_job_schedule()', 'execute'), 'the service role cannot run it');
select ok((select proconfig::text from pg_proc where oid = 'private.install_job_schedule()'::regprocedure) like '%search_path=pg_catalog, pg_temp%',
  'it has a fixed search_path without public');

select throws_ok('select private.install_job_schedule()', '55000', null,
  'without pg_cron it refuses with a plain instruction and schedules nothing');

-- Happy path against stand-ins for pg_cron, pg_net and Vault (same signatures as on Supabase).
create schema cron;
create table cron.job (jobid bigserial primary key, jobname text unique, schedule text, command text);
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql
  as $f$ insert into cron.job (jobname, schedule, command) values (job_name, schedule, command) returning jobid $f$;
create function cron.unschedule(job_id bigint) returns boolean language sql
  as $f$ delete from cron.job where jobid = job_id returning true $f$;
create schema net;
create function net.http_get(url text, params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds integer default 5000)
  returns bigint language sql as $f$ select 1::bigint $f$;
-- CI's Supabase stack has a real Vault (supabase_vault); the plain local Postgres does not.
do $d$ begin
  if to_regclass('vault.decrypted_secrets') is null then
    create schema if not exists vault;
    create table vault.decrypted_secrets (name text, decrypted_secret text);
  end if;
end $d$;
create function pg_temp.set_secret(p_name text, p_value text) returns void language plpgsql as $f$
begin
  if to_regprocedure('vault.create_secret(text,text,text,uuid)') is not null then
    execute 'delete from vault.secrets where name = $1' using p_name;
    if p_value is not null then execute 'select vault.create_secret($1, $2)' using p_value, p_name; end if;
  else
    execute 'delete from vault.decrypted_secrets where name = $1' using p_name;
    if p_value is not null then
      execute 'insert into vault.decrypted_secrets (name, decrypted_secret) values ($1, $2)' using p_name, p_value;
    end if;
  end if;
end $f$;
select pg_temp.set_secret('rec_reports_app_url', null);
select pg_temp.set_secret('rec_reports_cron_secret', null);

select throws_ok('select private.install_job_schedule()', '22023', null, 'with no app address stored it refuses');
select pg_temp.set_secret('rec_reports_app_url', 'https://rec.example.com/');
select pg_temp.set_secret('rec_reports_cron_secret', 'short');
select throws_ok('select private.install_job_schedule()', '22023', null, 'an address with a trailing slash or path is refused');
select pg_temp.set_secret('rec_reports_app_url', 'https://rec.example.com');
select throws_ok('select private.install_job_schedule()', '22023', null, 'a secret under 32 characters is refused');
select pg_temp.set_secret('rec_reports_cron_secret', repeat('s', 40));
select is(private.install_job_schedule(),
  'scheduled 11 jobs: rec-reports-drain-outbox, rec-reports-deliver-notifications, rec-reports-task-overdue, rec-reports-uncovered-shifts, rec-reports-checklists, rec-reports-coverage, rec-reports-maintenance, rec-reports-time-clock, rec-reports-retention, rec-reports-records, rec-reports-report-emails',
  'with both secrets stored it schedules the eleven jobs (20261208000100 added rec-reports-checklists, 20261211000100 rec-reports-coverage, 20261212000100 rec-reports-maintenance, 20261213000100 rec-reports-time-clock, 20261222000600 rec-reports-retention, rec-reports-records and rec-reports-report-emails)');
select is(private.install_job_schedule(),
  'scheduled 11 jobs: rec-reports-drain-outbox, rec-reports-deliver-notifications, rec-reports-task-overdue, rec-reports-uncovered-shifts, rec-reports-checklists, rec-reports-coverage, rec-reports-maintenance, rec-reports-time-clock, rec-reports-retention, rec-reports-records, rec-reports-report-emails',
  'running it again is safe');
select is((select array_agg(jobname || ' ' || schedule order by jobname) from cron.job),
  array['rec-reports-checklists 4-59/15 * * * *', 'rec-reports-coverage 9-59/15 * * * *', 'rec-reports-deliver-notifications 1-59/5 * * * *', 'rec-reports-drain-outbox */5 * * * *',
        'rec-reports-maintenance 11 * * * *', 'rec-reports-records 30 10 * * *', 'rec-reports-report-emails 5 11 * * *', 'rec-reports-retention 23 7 * * *',
        'rec-reports-task-overdue 2-59/15 * * * *', 'rec-reports-time-clock 13-59/15 * * * *', 'rec-reports-uncovered-shifts 7-59/15 * * * *'],
  'and leaves exactly eleven jobs, on the 5- and 15-minute cadence, one hourly and three daily, staggered');
  'scheduled 9 jobs: rec-reports-drain-outbox, rec-reports-deliver-notifications, rec-reports-task-overdue, rec-reports-uncovered-shifts, rec-reports-checklists, rec-reports-coverage, rec-reports-maintenance, rec-reports-time-clock, rec-reports-schedule-imports',
  'with both secrets stored it schedules the nine jobs (20261208000100 added rec-reports-checklists, 20261211000100 rec-reports-coverage, 20261212000100 rec-reports-maintenance, 20261213000100 rec-reports-time-clock, 20261224000100 rec-reports-schedule-imports)');
select is(private.install_job_schedule(),
  'scheduled 9 jobs: rec-reports-drain-outbox, rec-reports-deliver-notifications, rec-reports-task-overdue, rec-reports-uncovered-shifts, rec-reports-checklists, rec-reports-coverage, rec-reports-maintenance, rec-reports-time-clock, rec-reports-schedule-imports',
  'running it again is safe');
select is((select array_agg(jobname || ' ' || schedule order by jobname) from cron.job),
  array['rec-reports-checklists 4-59/15 * * * *', 'rec-reports-coverage 9-59/15 * * * *', 'rec-reports-deliver-notifications 1-59/5 * * * *', 'rec-reports-drain-outbox */5 * * * *',
        'rec-reports-maintenance 11 * * * *', 'rec-reports-schedule-imports 37 * * * *', 'rec-reports-task-overdue 2-59/15 * * * *', 'rec-reports-time-clock 13-59/15 * * * *',
        'rec-reports-uncovered-shifts 7-59/15 * * * *'],
  'and leaves exactly nine jobs, on the 5- and 15-minute cadence and two hourly, staggered');
  'scheduled 9 jobs: rec-reports-drain-outbox, rec-reports-deliver-notifications, rec-reports-task-overdue, rec-reports-uncovered-shifts, rec-reports-checklists, rec-reports-coverage, rec-reports-maintenance, rec-reports-time-clock, rec-reports-billing',
  'with both secrets stored it schedules the nine jobs (20261208000100 added rec-reports-checklists, 20261211000100 rec-reports-coverage, 20261212000100 rec-reports-maintenance, 20261213000100 rec-reports-time-clock, 20261223000100 rec-reports-billing)');
select is(private.install_job_schedule(),
  'scheduled 9 jobs: rec-reports-drain-outbox, rec-reports-deliver-notifications, rec-reports-task-overdue, rec-reports-uncovered-shifts, rec-reports-checklists, rec-reports-coverage, rec-reports-maintenance, rec-reports-time-clock, rec-reports-billing',
  'running it again is safe');
select is((select array_agg(jobname || ' ' || schedule order by jobname) from cron.job),
  array['rec-reports-billing 10 7 * * *', 'rec-reports-checklists 4-59/15 * * * *', 'rec-reports-coverage 9-59/15 * * * *', 'rec-reports-deliver-notifications 1-59/5 * * * *', 'rec-reports-drain-outbox */5 * * * *',
        'rec-reports-maintenance 11 * * * *', 'rec-reports-task-overdue 2-59/15 * * * *', 'rec-reports-time-clock 13-59/15 * * * *',
        'rec-reports-uncovered-shifts 7-59/15 * * * *'],
  'and leaves exactly nine jobs, on the 5- and 15-minute cadence, one hourly and one daily, staggered');
select ok(not exists (select 1 from cron.job where command like '%' || repeat('s', 40) || '%')
          and (select bool_and(command like '%vault.decrypted_secrets%' and command like '%/api/cron/%') from cron.job),
  'the secret is not written into the job; each run reads it from Vault and calls its /api/cron route');

select * from finish();
rollback;
