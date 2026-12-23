-- Disposable migrated database only. The handler error sequence advances even on rollback.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL ROLE structs_indexer;

DO $$
DECLARE
    error_id bigint;
BEGIN
    IF (SELECT rolsuper FROM pg_roles WHERE rolname=current_user) THEN
        RAISE EXCEPTION 'requires a non-superuser indexer';
    END IF;
    IF has_schema_privilege('structs','CREATE') OR has_schema_privilege('sync_state','CREATE')
       OR has_table_privilege('structs.ledger','UPDATE,DELETE,TRUNCATE')
       OR has_column_privilege('structs.oidc_client','client_secret_hash','SELECT') THEN
        RAISE EXCEPTION 'unexpected indexer privileges';
    END IF;

    INSERT INTO sync_state.genesis_log(chain_id,source,genesis_time,sha256,rows_per_section,total_rows)
    VALUES ('indexer-fixture','file:fixture',now(),repeat('0',64),'{}',0)
    ON CONFLICT (chain_id) DO UPDATE SET sha256=EXCLUDED.sha256;

    -- Advance both watermarks through the upgrade, including the conflict paths.
    FOR h IN 4795999..4796000 LOOP
        INSERT INTO sync_state.block_log(chain_id,height,block_hash,block_time,num_txs,num_events)
        VALUES ('indexer-fixture',h,h::text,now(),1,1)
        ON CONFLICT (chain_id,height) DO UPDATE SET block_hash=EXCLUDED.block_hash;
        INSERT INTO sync_state.sync_cursor(chain_id,last_height,last_block_hash,last_block_time,status,lag_blocks,tip_height)
        VALUES ('indexer-fixture',h,h::text,now(),'current',0,h)
        ON CONFLICT (chain_id) DO UPDATE SET last_height=EXCLUDED.last_height,
            last_block_hash=EXCLUDED.last_block_hash,tip_height=EXCLUDED.tip_height;
        INSERT INTO structs.current_block(chain,height,updated_at,status,lag_blocks,tip_height)
        VALUES ('indexer-fixture',h,now(),'current',0,h)
        ON CONFLICT (chain) DO UPDATE SET height=EXCLUDED.height,tip_height=EXCLUDED.tip_height;
        INSERT INTO sync_state.unknown_event_log(chain_id,composite_key,count,first_seen_height,last_seen_height)
        VALUES ('indexer-fixture','fixture.key',1,h,h)
        ON CONFLICT (chain_id,composite_key) DO UPDATE
        SET count=unknown_event_log.count+1,last_seen_height=EXCLUDED.last_seen_height;
    END LOOP;
    IF NOT EXISTS (
        SELECT FROM sync_state.sync_cursor c
        JOIN structs.current_block b ON b.chain=c.chain_id AND b.height=c.last_height
        JOIN sync_state.block_log l ON l.chain_id=c.chain_id AND l.height=c.last_height AND l.block_hash=c.last_block_hash
        WHERE c.chain_id='indexer-fixture' AND c.last_height=4796000
    ) THEN
        RAISE EXCEPTION 'indexer watermarks did not advance together';
    END IF;

    INSERT INTO sync_state.handler_error_log(chain_id,height,composite_key,error)
    VALUES ('indexer-fixture',4796000,'fixture.key','test') RETURNING id INTO error_id;
    UPDATE sync_state.handler_error_log SET resolved_at=now(),resolved_by='reprocess-errors'
    WHERE id=error_id AND resolved_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'failed to resolve handler error'; END IF;
    INSERT INTO sync_state.verification_report(run_id,scope,height,status)
    VALUES (gen_random_uuid(),'fixture',4796000,'pass');
END;
$$;

-- Raw mirroring upserts the header and replaces the child rows on replay.
INSERT INTO sync_state.raw_blocks(chain_id,height,block_hash,block_time,num_txs)
VALUES ('indexer-fixture',4796000,'4796000',now(),1)
ON CONFLICT (chain_id,height) DO UPDATE SET block_hash=EXCLUDED.block_hash;
COPY sync_state.raw_tx_results(chain_id,height,tx_index,tx_hash,code,gas_used,raw_json) FROM STDIN WITH (FORMAT csv);
indexer-fixture,4796000,0,fixture,0,1,{}
\.
COPY sync_state.raw_events(chain_id,height,tx_index,event_index,event_type) FROM STDIN WITH (FORMAT csv);
indexer-fixture,4796000,0,0,fixture
\.
COPY sync_state.raw_attributes(chain_id,height,tx_index,event_index,key,value,composite_key) FROM STDIN WITH (FORMAT csv);
indexer-fixture,4796000,0,0,key,value,fixture.key
\.
DELETE FROM sync_state.raw_tx_results WHERE chain_id='indexer-fixture' AND height=4796000;
DELETE FROM sync_state.raw_events WHERE chain_id='indexer-fixture' AND height=4796000;
DELETE FROM sync_state.raw_attributes WHERE chain_id='indexer-fixture' AND height=4796000;

-- Even an empty reconciliation checks the caller's TEMP and drift log privileges.
SELECT count(*) FROM structs.planet_activity_player_reconcile(TRUE, interval '0 seconds');
ROLLBACK;
