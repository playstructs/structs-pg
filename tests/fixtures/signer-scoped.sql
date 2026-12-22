-- The enclosing test owns the transaction and grants. Without the v024
-- runner, leave the original v022 fixture and readiness evidence intact.
\ir v022-signer.sql
\if :{?v024_scoped}
DELETE FROM structs.production_clock;
DELETE FROM sync_state.v024_contract;
UPDATE sync_state.sync_cursor SET last_height=4796000,tip_height=4796000;
UPDATE sync_state.economy_contract SET last_height=4796000;
UPDATE structs.current_block SET height=4796000,tip_height=4796000;
UPDATE structs.api_refresh_state SET source_height=4796000;
INSERT INTO structs.api_refresh_state(model,source_height,source_time,refreshed_at,inventory_authority)
SELECT m,4796000,'2026-10-30T00:00:00Z',now(),'ledger'
FROM unnest(ARRAY['guild_bank','leaderboard_player','leaderboard_guild','leaderboard_reactor',
                  'leaderboard_provider','leaderboard_substation','work']) m;
INSERT INTO sync_state.v024_contract VALUES ('structstestnet-111',4796000,repeat('A',64),4796000,repeat('A',64));
\ir v024-activation.sql
INSERT INTO structs.production_clock VALUES (true,'structstestnet-111',4796000,'2026-10-30T00:00:00Z',
    20756,1,86400,3,6,1,0);
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM structs.api_readiness()
                   WHERE transaction_ready AND protocol='v0.24.0' AND indexed_height::bigint=4796000) THEN
        RAISE EXCEPTION 'scoped fixture missing activation evidence';
    END IF;
END $$;
\endif
