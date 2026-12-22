-- Verify structs-pg:v024-indexing on pg
BEGIN;
SELECT provider_id,agreement_id,denom,paid,requested,shortfall FROM view.provider_revenue_shortfall WHERE FALSE;
SELECT fleet_id,planet_id,state FROM view.active_raid WHERE FALSE;
DO $$
BEGIN
    IF (SELECT count(*) FROM sync_state.report_progress)<>1
       OR NOT has_table_privilege('structs_webapp','view.provider_revenue_shortfall','SELECT')
       OR NOT has_table_privilege('structs_indexer','view.active_raid','SELECT')
       OR EXISTS (SELECT FROM structs.stat_rollup_metric m WHERE NOT EXISTS (
            SELECT FROM pg_attribute WHERE attrelid=m.stat_table::regclass AND attname='sample_order' AND NOT attisdropped))
       OR NOT EXISTS (SELECT FROM cron.job WHERE jobname='planet_activity_player_reconciler'
                      AND command='SELECT structs.reconcile_indexed_activity();')
       OR (SELECT count(*) FROM timescaledb_information.jobs
             WHERE proc_name='policy_refresh_continuous_aggregate' AND hypertable_schema='structs'
               AND hypertable_name IN ('planet_activity_hourly','planet_activity_daily','planet_activity_player_daily')
               AND config->>'start_offset' IS NULL)<>3 THEN
        RAISE EXCEPTION 'incomplete indexed history support';
    END IF;
    IF structs.stat_rollup_snapshot(date_trunc('hour',now())+interval '1 hour') <> 0 THEN
        RAISE EXCEPTION 'published an incomplete hour';
    END IF;
END $$;
ROLLBACK;
