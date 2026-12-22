-- Verify structs-pg:v024-staking-ledger on pg
BEGIN;
DO $$
DECLARE missing bigint;
BEGIN
    IF NOT has_function_privilege('structs_indexer','sync_state.repair_staking_ledger()','EXECUTE')
       OR NOT has_table_privilege('structs_indexer','sync_state.staking_ledger_gaps','SELECT')
       OR NOT has_table_privilege('structs_indexer','sync_state.staking_ledger_evidence','SELECT') THEN
        RAISE EXCEPTION 'staking ledger repair permissions missing';
    END IF;
    SELECT count(*) INTO missing FROM sync_state.staking_ledger_gaps;
    IF missing>0 THEN
        RAISE WARNING '% native staking ledger receipts need evidence. Inspect sync_state.staking_ledger_gaps',missing;
    END IF;
END $$;
ROLLBACK;
