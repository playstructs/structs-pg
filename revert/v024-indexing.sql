-- Revert structs-pg:v024-indexing from pg
BEGIN;
SET LOCAL lock_timeout='5s';
DO $$
DECLARE j record;
    extension_schema text;
BEGIN
    SELECT n.nspname INTO STRICT extension_schema
    FROM pg_extension e JOIN pg_namespace n ON n.oid=e.extnamespace WHERE e.extname='timescaledb';
    IF EXISTS (SELECT FROM sync_state.v024_contract) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting v024-indexing';
    END IF;
    FOR j IN SELECT job_id,original_offsets->job_id::text AS original
        FROM timescaledb_information.jobs CROSS JOIN sync_state.report_progress
        WHERE proc_name='policy_refresh_continuous_aggregate' AND hypertable_schema='structs'
          AND original_offsets ? job_id::text AND hypertable_name IN ('planet_activity_hourly','planet_activity_daily','planet_activity_player_daily')
    LOOP
        EXECUTE format('SELECT %I.alter_job($1,config_merge=>$2)',extension_schema)
            USING j.job_id,jsonb_build_object('start_offset',j.original);
    END LOOP;
    FOR j IN SELECT stat_table::regclass AS rel FROM structs.stat_rollup_metric ORDER BY metric LOOP
        EXECUTE format('ALTER TABLE %s DROP COLUMN sample_order',j.rel);
    END LOOP;
END $$;
SELECT cron.alter_job(jobid,command=>(SELECT original_reconciler FROM sync_state.report_progress))
FROM cron.job WHERE jobname='planet_activity_player_reconciler';
DROP FUNCTION structs.reconcile_indexed_activity();
DROP FUNCTION structs.stat_rollup_snapshot(timestamptz);
ALTER FUNCTION structs.stat_rollup_snapshot_legacy(timestamptz) RENAME TO stat_rollup_snapshot;
GRANT EXECUTE ON FUNCTION structs.stat_rollup_snapshot(timestamptz) TO PUBLIC;
DROP TABLE sync_state.report_progress;
DROP INDEX structs.api_inventory_player_denom_idx;
DROP VIEW view.active_raid, view.provider_revenue_shortfall;
COMMIT;
