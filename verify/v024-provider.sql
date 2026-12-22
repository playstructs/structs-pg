-- Verify structs-pg:v024-provider on pg
BEGIN;
SELECT 'structs.ibc_unmatched_movement_idx'::regclass,'structs.ibc_packet_ledger_leg_idx'::regclass;
SELECT rate_capacity,closing,collateral_reserve,pending_earnings,reserve_set_aside
    FROM structs.provider WHERE FALSE;
SELECT rate_capacity,closing,reserve_set_aside FROM structs.api_leaderboard_provider WHERE FALSE;
SELECT rate_per_mw FROM structs.provider_offer WHERE FALSE;
SELECT source,destination,operation,provider_id FROM structs.sweep_incomplete WHERE FALSE;
SELECT provider_id,owner_id,rate_denom,collateral_address,earnings_address FROM structs.provider_recovery WHERE FALSE;
SELECT source_channel,sequence,packet_data,kind,ack_success,ack_error,refunded,ledger_event_index,local_denom,local_address,local_amount FROM structs.ibc_packet_event WHERE FALSE;
SELECT address,denom,amount_p,action,remote_address,packet_event_index,latest_event FROM view.ibc_ledger WHERE FALSE;
DO $$
BEGIN
    IF to_regclass('sync_state.v024_provider_snapshot_idx') IS NULL THEN
        RAISE EXCEPTION 'missing provider snapshot index';
    END IF;
    IF NOT has_table_privilege('structs_indexer','structs.provider_recovery','DELETE')
       OR NOT has_table_privilege('structs_indexer','structs.sweep_incomplete','INSERT')
       OR NOT has_table_privilege('structs_indexer','structs.ibc_packet_event','INSERT')
       OR NOT has_table_privilege('structs_webapp','view.ibc_ledger','SELECT')
       OR NOT has_table_privilege('structs_webapp','structs.provider_offer','SELECT') THEN
        RAISE EXCEPTION 'v0.24 provider privileges are incomplete';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_constraint WHERE conrelid='structs.provider'::regclass
                   AND conname='provider_ledger_valid' AND convalidated) THEN
        RAISE EXCEPTION 'missing or unvalidated provider accounting constraint';
    END IF;
END
$$;
ROLLBACK;
