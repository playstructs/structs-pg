-- Disposable database only. Keep native stake separate from validator
-- history and require a complete indexed snapshot in either supported era.
\set ON_ERROR_STOP on
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('structs.api_work_refresh'));
DELETE FROM sync_state.sync_cursor;
DELETE FROM structs.current_block;
DELETE FROM sync_state.economy_contract;
DELETE FROM sync_state.v024_contract;
DELETE FROM structs.production_clock;
DELETE FROM structs.api_refresh_state;

INSERT INTO sync_state.sync_cursor(chain_id,last_height,last_block_hash,last_block_time,tip_height,status)
VALUES ('structstestnet-111',4795999,repeat('A',64),to_timestamp(1728000000),4795999,'current');
INSERT INTO structs.current_block(chain,height,tip_height,status)
VALUES ('structstestnet-111',4795999,4795999,'current');
INSERT INTO sync_state.economy_contract(chain_id,contract,activation_height,last_height,last_block_hash)
VALUES ('structstestnet-111','events-v022-1',3353000,4795999,repeat('A',64));
INSERT INTO structs.api_refresh_state(model,source_height,source_time,inventory_authority)
SELECT m,4795999,to_timestamp(1728000000),CASE WHEN m='inventory' THEN 'current-claims-v1' ELSE 'ledger' END
FROM unnest(ARRAY['inventory','guild_bank','leaderboard_player','leaderboard_guild',
                  'leaderboard_reactor','leaderboard_provider','leaderboard_substation','work']) m;

INSERT INTO structs.guild(id,primary_reactor_id) VALUES ('0-990997','3-990997');
INSERT INTO structs.reactor(id,validator,default_commission)
VALUES ('3-990997','structsvaloper1reactor',0.5);
INSERT INTO structs.player(id,primary_address,guild_id)
VALUES ('1-990997','reactor-wallet-990997','0-990997');
INSERT INTO structs.vault(owner_id,address,account_number)
VALUES ('1-990997','reactor-vault-990997',123);
INSERT INTO structs.infusion(destination_id,address,destination_type,player_id,owner_id,
                              fuel_p,defusing_p,power_p,ratio_p,commission)
VALUES ('3-990997','reactor-vault-990997','reactor','1-990997','1-990997',9,999,3,1,0.5);
INSERT INTO sync_state.native_staking_snapshot
    (chain_id,address,required_height,source_height,bonded,unbonding,fetched_at,positions_complete)
VALUES ('structstestnet-111','reactor-vault-990997',4795999,4795999,9007199254740993,42,now(),true),
       ('structstestnet-111','reactor-wallet-990997',4795999,4795999,0,0,now(),true);
INSERT INTO sync_state.native_staking_position(chain_id,address,validator,bonded,unbonding,unbonding_entries)
VALUES ('structstestnet-111','reactor-vault-990997','structsvaloper1reactor',9007199254740993,42,1);

CREATE FUNCTION pg_temp.check_reactor(h bigint, reason text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE r jsonb:=structs.api_player_reactor('1-990997');
BEGIN
    IF r#>>'{positions_meta,height}' IS DISTINCT FROM h::text
        OR r#>>'{positions_meta,reason}' IS DISTINCT FROM reason
        OR r#>>'{positions_meta,complete}' IS DISTINCT FROM (reason IS NULL)::text
        OR r#>>'{positions_meta,eligibility_checked}' IS DISTINCT FROM 'false'
        OR r->>'fuel_p' IS DISTINCT FROM (CASE WHEN reason IS NULL THEN '9007199254740993' END)
        OR r->>'defusing_p' IS DISTINCT FROM (CASE WHEN reason IS NULL THEN '42' END)
        OR r->>'owner_power_p' IS DISTINCT FROM (CASE WHEN reason IS DISTINCT FROM 'snapshot_unavailable' THEN '1' END)
        OR (reason='snapshot_unavailable' AND r#>>'{positions,0,fuel_p}' IS NOT NULL)
    THEN RAISE EXCEPTION 'reactor at % expected reason %, received %',h,reason,r; END IF;
END $$;

-- A legacy pre-v0.22 inventory can be ready for other reads. That alone
-- does not establish that the native reactor contract exists.
SAVEPOINT early;
UPDATE sync_state.sync_cursor SET last_height=3352999,tip_height=3352999;
UPDATE structs.current_block SET height=3352999,tip_height=3352999;
UPDATE structs.api_refresh_state SET source_height=3352999;
UPDATE sync_state.native_staking_snapshot SET required_height=3352999,source_height=3352999
WHERE address IN ('reactor-vault-990997','reactor-wallet-990997');
SELECT pg_temp.check_reactor(3352999,'snapshot_unavailable');
ROLLBACK TO early;

SET LOCAL ROLE structs_webapp;
SELECT pg_temp.check_reactor(4795999);
RESET ROLE;

-- Crossing the observed tip pauses sends and preserves complete legacy reads.
UPDATE sync_state.sync_cursor SET tip_height=4796000;
SELECT pg_temp.check_reactor(4795999);

UPDATE sync_state.sync_cursor SET last_height=4796000,last_block_hash=repeat('B',64);
UPDATE structs.current_block SET height=4796000,tip_height=4796000;
UPDATE sync_state.economy_contract SET last_height=4796000,last_block_hash=repeat('B',64);
UPDATE structs.api_refresh_state SET source_height=4796000;
SELECT pg_temp.check_reactor(4796000,'snapshot_unavailable');

INSERT INTO sync_state.v024_contract VALUES ('structstestnet-111',4796000,repeat('B',64),4796000,repeat('B',64));
INSERT INTO structs.struct_type(id,type,build_difficulty) VALUES (1,'Command Ship',160)
ON CONFLICT (id) DO UPDATE SET type=EXCLUDED.type,build_difficulty=EXCLUDED.build_difficulty;
INSERT INTO sync_state.v024_event VALUES ('structstestnet-111',4796000,repeat('B',64),
    to_timestamp(1728000000),0,-1,-1,990997,'structs.structs.EventProductionDay','{}');
SELECT pg_temp.check_reactor(4796000,'snapshot_unavailable');
INSERT INTO structs.production_clock VALUES (true,'structstestnet-111',4796000,to_timestamp(1728000000),20000,1,86400,3,6,1,0);

SET LOCAL ROLE structs_webapp;
SELECT pg_temp.check_reactor(4796000);
RESET ROLE;
UPDATE structs.api_refresh_state SET source_height=4795999 WHERE model='work';
SELECT pg_temp.check_reactor(4796000,'snapshot_unavailable');
UPDATE structs.api_refresh_state SET source_height=4796000 WHERE model='work';

-- A stale native position cannot become a confirmed zero. Applied power
-- remains independently knowable with complete game-state coverage.
UPDATE sync_state.native_staking_snapshot SET required_height=4796000 WHERE address='reactor-vault-990997';
SELECT pg_temp.check_reactor(4796000,'native_unavailable');
ROLLBACK;
