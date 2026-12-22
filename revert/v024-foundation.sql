-- Revert structs-pg:v024-foundation from pg
BEGIN;
SET LOCAL lock_timeout = '5s';
LOCK TABLE sync_state.v024_contract, sync_state.v024_event IN ACCESS EXCLUSIVE MODE;
DO $$
BEGIN
    IF EXISTS (SELECT FROM sync_state.v024_contract) OR EXISTS (SELECT FROM sync_state.v024_event) THEN
        RAISE EXCEPTION 'cannot remove committed v0.24 source history';
    END IF;
END $$;
DROP TABLE sync_state.v024_event, sync_state.v024_contract;
-- PostgreSQL does not support dropping a single enum label. Retain the
-- unused label so rollback never rewrites the historical stat hypertables.
COMMIT;
