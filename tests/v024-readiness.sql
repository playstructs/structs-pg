-- Exercise an older writer crossing H and a projection rebuild without source coverage.
\set ON_ERROR_STOP on
BEGIN;
DELETE FROM structs.current_block;
DELETE FROM sync_state.sync_cursor;
DELETE FROM sync_state.economy_contract;
DELETE FROM sync_state.v024_contract;
DELETE FROM structs.production_clock;
DELETE FROM structs.api_refresh_state;

INSERT INTO sync_state.sync_cursor(chain_id,last_height,last_block_hash,last_block_time,tip_height,status)
VALUES ('structstestnet-111',4795999,repeat('A',64),to_timestamp(1728000000),4796000,'current');
INSERT INTO structs.current_block(chain,height,tip_height,status)
VALUES ('structstestnet-111',4795999,4796000,'current');
INSERT INTO sync_state.economy_contract(chain_id,contract,activation_height,last_height,last_block_hash)
VALUES ('structstestnet-111','events-v022-1',3353000,4795999,repeat('A',64));
INSERT INTO structs.api_refresh_state(model,source_height,source_time,refreshed_at,inventory_authority)
SELECT m,4795999,to_timestamp(1728000000),now(),CASE WHEN m='inventory' THEN 'current-claims-v1' ELSE 'ledger' END
FROM unnest(ARRAY['inventory','guild_bank','leaderboard_player','leaderboard_guild',
                  'leaderboard_reactor','leaderboard_provider','leaderboard_substation','work']) m;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM structs.api_readiness() WHERE data_ready AND NOT transaction_ready
                   AND api_contract='structs-api-v022-1' AND observed_protocol='v0.24.0') THEN
        RAISE EXCEPTION 'cross-boundary tip must fence transactions and preserve legacy reads';
    END IF;
END $$;

UPDATE sync_state.sync_cursor SET last_height=4796000,last_block_hash=repeat('B',64);
UPDATE structs.current_block SET height=4796000;
UPDATE sync_state.economy_contract SET last_height=4796000,last_block_hash=repeat('B',64);
UPDATE structs.api_refresh_state SET source_height=4796000;

DO $$
BEGIN
    IF EXISTS (SELECT FROM structs.api_readiness() WHERE data_ready OR transaction_ready) THEN
        RAISE EXCEPTION 'legacy writer or rebuild claimed v024 coverage';
    END IF;
    INSERT INTO sync_state.v024_contract VALUES ('structstestnet-111',4796000,repeat('B',64),4796000,repeat('B',64));
    INSERT INTO structs.struct_type(id,type,build_difficulty) VALUES (1,'Command Ship',160)
    ON CONFLICT (id) DO UPDATE SET type=EXCLUDED.type,build_difficulty=EXCLUDED.build_difficulty;
    INSERT INTO sync_state.v024_event VALUES ('structstestnet-111',4796000,repeat('B',64),
        to_timestamp(1728000000),0,-1,-1,0,'structs.structs.EventProductionDay','{}');
    IF EXISTS (SELECT FROM structs.api_readiness() WHERE data_ready OR transaction_ready) THEN
        RAISE EXCEPTION 'missing clock accepted';
    END IF;
    INSERT INTO structs.production_clock VALUES (true,'structstestnet-111',4796000,to_timestamp(1728000000),20000,1,86400,3,6,1,0);
    IF NOT EXISTS (SELECT FROM structs.api_readiness() WHERE data_ready AND transaction_ready
                   AND protocol='v0.24.0' AND activation_height='4796000' AND api_contract='structs-api-v024-1') THEN
        RAISE EXCEPTION 'complete activation failed';
    END IF;
    UPDATE structs.production_clock SET block_time=block_time+interval '1 hour';
    IF EXISTS (SELECT FROM structs.api_readiness() WHERE data_ready OR transaction_ready) THEN
        RAISE EXCEPTION 'incorrect clock timestamp accepted';
    END IF;
    UPDATE structs.production_clock SET block_time=to_timestamp(1728000000);
    UPDATE structs.struct_type SET build_difficulty=200 WHERE id=1;
    IF EXISTS (SELECT FROM structs.api_readiness() WHERE data_ready OR transaction_ready) THEN
        RAISE EXCEPTION 'legacy Command Ship difficulty accepted';
    END IF;
    UPDATE structs.struct_type SET build_difficulty=160 WHERE id=1;
    UPDATE structs.api_refresh_state SET source_height=4795999 WHERE model='work';
    IF EXISTS (SELECT FROM structs.api_readiness(ARRAY[]::text[]) WHERE data_ready OR transaction_ready) THEN
        RAISE EXCEPTION 'empty required models bypassed stale work';
    END IF;
    UPDATE structs.api_refresh_state SET source_height=4796000 WHERE model='work';
    DELETE FROM sync_state.v024_event WHERE block_height=4796000;
    IF EXISTS (SELECT FROM structs.api_readiness() WHERE data_ready OR transaction_ready) THEN
        RAISE EXCEPTION 'missing activation receipt accepted';
    END IF;
END $$;
ROLLBACK;
