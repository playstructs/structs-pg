-- Revert structs-pg:v024-staking-ledger from pg
BEGIN;
SET LOCAL lock_timeout='5s';
DO $$
BEGIN
    IF EXISTS (SELECT FROM sync_state.v024_contract) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting v024-staking-ledger';
    END IF;
END $$;
-- Retain confirmed native transfers and balances. They are valid on v0.23.
DROP FUNCTION sync_state.repair_staking_ledger();
DROP VIEW sync_state.staking_ledger_evidence;
DROP VIEW sync_state.staking_ledger_gaps;
COMMIT;
