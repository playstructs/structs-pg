-- Deploy structs-pg:v024-indexing to pg
BEGIN;
SET LOCAL lock_timeout = '5s';

-- Partial settlement attempts are receipts. Only the payment is cash.
CREATE VIEW view.provider_revenue_shortfall AS
SELECT chain_id,block_height,block_hash,block_time,phase,tx_index,msg_index,event_index,
       detail->>'providerId' AS provider_id, NULLIF(detail->>'agreementId','') AS agreement_id,
       detail->>'denom' AS denom, (detail->>'requested')::numeric AS requested,
       (detail->>'paid')::numeric AS paid, (detail->>'shortfall')::numeric AS shortfall
FROM sync_state.v024_event e
CROSS JOIN LATERAL (SELECT e.payload->'eventProviderRevenueShortfallDetail' AS detail) d
WHERE event_type='structs.structs.EventProviderRevenueShortfall'
  AND chain_id='structstestnet-111' AND block_height>=4796000;

-- A winning fleet may have left by the time success is announced.
-- Read the current challenger from the queue, including shielded raids.
CREATE VIEW view.active_raid AS
SELECT w.planet_id,w.object_id AS fleet_id,w.player_id,w.block_start,w.state,w.height
FROM view.timed_opening w JOIN structs.planet p ON p.id=w.planet_id AND p.location_list_start=w.object_id
WHERE w.category='RAID' AND w.state<>'queued';
GRANT SELECT ON view.provider_revenue_shortfall,view.active_raid TO structs_indexer,structs_webapp;

-- Preserve revoked history. Suppress historical GRASS traffic during repair.
DO $$
DECLARE suppress boolean;
BEGIN
    SELECT tgenabled='O' INTO STRICT suppress FROM pg_trigger
    WHERE tgrelid='structs.player_address'::regclass AND tgname='player_address_notify';
    IF suppress THEN ALTER TABLE structs.player_address DISABLE TRIGGER player_address_notify; END IF;
    UPDATE structs.player_address a SET guild_id=p.guild_id,updated_at=now()
    FROM structs.player p
    WHERE a.status='approved' AND a.player_id=p.id AND a.guild_id IS DISTINCT FROM p.guild_id;
    IF suppress THEN ALTER TABLE structs.player_address ENABLE TRIGGER player_address_notify; END IF;
END $$;

CREATE INDEX api_inventory_player_denom_idx ON structs.api_inventory(denom,owner_id)
    WHERE owner_type='player';

-- Retain the order of changes to the same object in one block. A block's
-- rows for each metric always travel together in one ordered COPY.
DO $$
DECLARE m record;
BEGIN
    FOR m IN SELECT stat_table::regclass AS rel FROM structs.stat_rollup_metric ORDER BY metric LOOP
        EXECUTE format('ALTER TABLE %s ADD COLUMN sample_order integer',m.rel);
    END LOOP;
END $$;

-- The first pass seeds from observations preceding the boundary. A new
-- replay starts at its first block. Later passes resume at the next hour.
CREATE TABLE sync_state.report_progress (
    singleton boolean PRIMARY KEY DEFAULT TRUE CHECK (singleton),
    next_hour timestamptz,
    seeded boolean NOT NULL DEFAULT FALSE,
    activity_since timestamptz,
    -- Restore operator-specific job settings on a pre-activation revert.
    original_offsets jsonb DEFAULT (jsonb_build_object()),
    original_reconciler text
);
INSERT INTO sync_state.report_progress(next_hour,activity_since)
SELECT date_trunc('hour',min(last_block_time),'UTC') - interval '1 hour',min(last_block_time)
FROM sync_state.sync_cursor;
REVOKE ALL ON sync_state.report_progress FROM PUBLIC;
-- Remove any wall-clock snapshots for hours the indexed state cannot cover.
DELETE FROM structs.stat_rollup r USING sync_state.report_progress p
WHERE r.bucket >= p.next_hour + interval '1 hour'
   OR (p.next_hour IS NULL AND r.source='snapshot' AND r.samples=0 AND r.population=0);

ALTER FUNCTION structs.stat_rollup_snapshot(timestamptz) RENAME TO stat_rollup_snapshot_legacy;
REVOKE ALL ON FUNCTION structs.stat_rollup_snapshot_legacy(timestamptz) FROM PUBLIC;

-- The existing :02 job consumes completed, committed hours only. Backlogs
-- collapse into one set-based pass per metric per month of chain time. No
-- writer lock, current-state scan or writes to an already published hour.
CREATE FUNCTION structs.stat_rollup_snapshot(p_bucket timestamptz DEFAULT NULL)
RETURNS bigint LANGUAGE plpgsql SET timezone='UTC' SET max_parallel_workers_per_gather=0 AS $$
DECLARE
    cursor_time timestamptz;
    first_hour timestamptz;
    until_hour timestamptz;
    seeded_before boolean;
    m record;
    type_expr text;
    type_predicate text;
    prior_sql text;
    affected bigint;
    total bigint := 0;
BEGIN
    SELECT next_hour, seeded INTO STRICT first_hour, seeded_before
    FROM sync_state.report_progress FOR UPDATE;
    SELECT c.last_block_time INTO cursor_time
    FROM sync_state.sync_cursor c JOIN structs.current_block b
        ON b.chain=c.chain_id AND b.height=c.last_height
    WHERE c.status='current' AND c.last_height>0
      AND (SELECT count(*)=1 FROM sync_state.sync_cursor)
      AND (SELECT count(*)=1 FROM structs.current_block);
    IF cursor_time IS NULL THEN RETURN 0; END IF;
    until_hour := date_trunc('hour',least(cursor_time,now()));
    IF p_bucket IS NOT NULL THEN
        IF p_bucket<>date_trunc('hour',p_bucket) OR p_bucket>=until_hour THEN RETURN 0; END IF;
        until_hour := p_bucket + interval '1 hour';
    END IF;
    IF first_hour IS NULL THEN
        SELECT date_trunc('hour',block_time) INTO first_hour
        FROM sync_state.block_log WHERE chain_id=(SELECT chain_id FROM sync_state.sync_cursor)
        ORDER BY height LIMIT 1;
        IF first_hour IS NULL THEN RETURN 0; END IF;
    END IF;
    IF first_hour>=until_hour THEN RETURN 0; END IF;
    until_hour := least(until_hour,first_hour+interval '31 days');

    FOR m IN SELECT metric,stat_table::regclass AS rel,family,object_type
             FROM structs.stat_rollup_metric ORDER BY metric LOOP
        type_expr := CASE WHEN m.family=1 THEN 's.object_type'
                          ELSE format('%L::structs.object_type',m.object_type) END;
        type_predicate := CASE WHEN m.family=1 THEN 'AND s.object_type=k.ot' ELSE '' END;
        IF NOT seeded_before THEN
            -- Seed once, including dormant objects with no in-range sample.
            prior_sql := format($q$
                SELECT DISTINCT ON (%1$s,s.object_index) %1$s AS ot,s.object_index AS idx,s.value AS val
                FROM %2$s s WHERE s.time<$1
                ORDER BY %1$s,s.object_index,s.time DESC,s.block_height DESC NULLS LAST,s.sample_order DESC NULLS LAST
            $q$,type_expr,m.rel);
        ELSE
            -- The object/time indexes supply only the previous values needed
            -- to apply changes to the preceding hour's totals.
            prior_sql := format($q$
                SELECT k.ot,k.idx,v.value AS val FROM (SELECT DISTINCT ot,idx FROM observed) k
                CROSS JOIN LATERAL (
                    SELECT s.value FROM %1$s s WHERE s.object_index=k.idx %2$s AND s.time<$1
                    ORDER BY s.time DESC,s.block_height DESC NULLS LAST,s.sample_order DESC NULLS LAST LIMIT 1
                ) v
            $q$,m.rel,type_predicate);
        END IF;
        EXECUTE format($q$
            WITH observed AS MATERIALIZED (
                SELECT DISTINCT ON (ot,idx,bucket)
                       %1$s AS ot,s.object_index AS idx,date_trunc('hour',s.time) AS bucket,s.value AS val,
                       count(*) OVER (PARTITION BY %1$s,s.object_index,date_trunc('hour',s.time)) AS samples
                FROM %2$s s WHERE s.time >= $1 AND s.time < $2
                ORDER BY ot,idx,bucket,s.time DESC,s.block_height DESC NULLS LAST,s.sample_order DESC NULLS LAST
            ), prior AS MATERIALIZED (%3$s), initial AS (
                SELECT ot,sum(val) AS amount,count(*) AS population FROM prior WHERE NOT $4 GROUP BY ot
                UNION ALL
                SELECT object_type,sum,population FROM structs.stat_rollup
                WHERE $4 AND metric=$3 AND bucket=$1-interval '1 hour'
            ), changes AS (
                SELECT o.ot,o.bucket,o.samples,o.val,lag(o.val,1,p.val) OVER
                    (PARTITION BY o.ot,o.idx ORDER BY o.bucket) AS previous
                FROM observed o LEFT JOIN prior p USING (ot,idx)
            ), deltas AS (
                SELECT ot,bucket,sum(val-coalesce(previous,0)) AS amount,
                       count(*) FILTER (WHERE previous IS NULL) AS added,sum(samples) AS samples
                FROM changes GROUP BY ot,bucket
            ), timeline AS (
                SELECT t.ot,g.bucket FROM (SELECT ot FROM initial UNION SELECT ot FROM deltas) t
                CROSS JOIN generate_series($1,$2-interval '1 hour',interval '1 hour') g(bucket)
            ), totals AS (
                SELECT ot,bucket,coalesce(i.amount,0)+sum(coalesce(d.amount,0)) OVER w AS amount,
                       coalesce(i.population,0)+sum(coalesce(d.added,0)) OVER w AS population,
                       coalesce(d.samples,0) AS samples
                FROM timeline LEFT JOIN initial i USING (ot) LEFT JOIN deltas d USING (ot,bucket)
                WINDOW w AS (PARTITION BY ot ORDER BY bucket)
            )
            INSERT INTO structs.stat_rollup AS r(bucket,metric,object_type,sum,population,samples,source)
            SELECT bucket,$3,ot,amount,population,samples,'backfill' FROM totals WHERE population>0
            ON CONFLICT (metric,object_type,bucket) DO UPDATE SET
                sum=EXCLUDED.sum,population=EXCLUDED.population,samples=EXCLUDED.samples,source=EXCLUDED.source
            WHERE (r.sum,r.population,r.samples,r.source) IS DISTINCT FROM
                  (EXCLUDED.sum,EXCLUDED.population,EXCLUDED.samples,EXCLUDED.source)
        $q$,type_expr,m.rel,prior_sql) USING first_hour,until_hour,m.metric,seeded_before;
        GET DIAGNOSTICS affected = ROW_COUNT;
        total := total + affected;
    END LOOP;
    UPDATE sync_state.report_progress SET next_hour=until_hour,seeded=TRUE;
    RETURN total;
END $$;
COMMENT ON FUNCTION structs.stat_rollup_snapshot(timestamptz) IS
    'Resume hourly statistics through the requested completed hour, capped at the committed cursor and 31 days per call.';

-- Keep the existing cron ownership and intervals. Let Timescale process old
-- invalidations as well as the recent tail, without forcing a full rebuild.
DO $$
DECLARE j record;
    extension_schema text;
BEGIN
    SELECT n.nspname INTO STRICT extension_schema
    FROM pg_extension e JOIN pg_namespace n ON n.oid=e.extnamespace WHERE e.extname='timescaledb';
    UPDATE sync_state.report_progress SET original_reconciler=(
        SELECT command FROM cron.job WHERE jobname='planet_activity_player_reconciler');
    FOR j IN SELECT job_id,config FROM timescaledb_information.jobs
        WHERE proc_name='policy_refresh_continuous_aggregate' AND hypertable_schema='structs'
          AND hypertable_name IN ('planet_activity_hourly','planet_activity_daily','planet_activity_player_daily')
    LOOP
        UPDATE sync_state.report_progress SET original_offsets=original_offsets ||
            jsonb_build_object(j.job_id::text,j.config->'start_offset');
        EXECUTE format('SELECT %I.alter_job($1,config_merge=>$2)',extension_schema)
            USING j.job_id,jsonb_build_object('start_offset',NULL);
    END LOOP;
END $$;

-- Include activity imported outside the normal two-day check. Keep the
-- existing drift-only diagnostics and ownership at the time of the action.
CREATE FUNCTION structs.reconcile_indexed_activity() RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    started timestamptz;
    indexed timestamptz;
    differences bigint;
BEGIN
    SELECT activity_since INTO STRICT started FROM sync_state.report_progress FOR UPDATE;
    SELECT c.last_block_time INTO indexed FROM sync_state.sync_cursor c JOIN structs.current_block b
          ON c.chain_id=b.chain AND c.last_height=b.height WHERE c.status='current';
    IF indexed IS NULL OR indexed<=started THEN RETURN 0; END IF;
    IF started IS NULL THEN
        SELECT block_time INTO started FROM sync_state.block_log
        WHERE chain_id=(SELECT chain_id FROM sync_state.sync_cursor) ORDER BY height LIMIT 1;
    END IF;
    IF started IS NULL THEN RETURN 0; END IF;
    SELECT count(*) INTO differences FROM structs.planet_activity_player_reconcile(TRUE,
        greatest(interval '2 days',clock_timestamp()-started+interval '1 minute'));
    UPDATE sync_state.report_progress SET activity_since=indexed;
    RETURN differences;
END $$;
SELECT cron.alter_job(jobid,command=>'SELECT structs.reconcile_indexed_activity();')
FROM cron.job WHERE jobname='planet_activity_player_reconciler';

COMMIT;
