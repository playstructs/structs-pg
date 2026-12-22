-- Verify structs-pg:v024-foundation on pg
BEGIN;
SELECT chain_id, activation_height, activation_hash, last_height, last_block_hash
  FROM sync_state.v024_contract WHERE FALSE;
SELECT chain_id, block_height, block_hash, block_time, phase, tx_index,
       msg_index, event_index, event_type, payload FROM sync_state.v024_event WHERE FALSE;
SELECT 'fleetDepot'::structs.object_type;
SELECT 1 / (has_table_privilege('structs_indexer','sync_state.v024_contract','SELECT')
            AND has_table_privilege('structs_indexer','sync_state.v024_contract','INSERT')
            AND has_table_privilege('structs_indexer','sync_state.v024_contract','UPDATE')
            AND has_table_privilege('structs_indexer','sync_state.v024_event','SELECT')
            AND has_table_privilege('structs_indexer','sync_state.v024_event','INSERT'))::int;
ROLLBACK;
