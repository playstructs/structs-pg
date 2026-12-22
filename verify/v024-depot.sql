-- Verify structs-pg:v024-depot on pg
BEGIN;
SELECT 'sync_state.v024_build_created_idx'::regclass;
SELECT location_list_end, location_list_count, location_list_extra FROM structs.planet WHERE FALSE;
SELECT planet_id, first_fleet_id, last_fleet_id, visitor_count, extra, capacity FROM view.planet_queue WHERE FALSE;
SELECT id, guild_id, denom, substation_id, vault_address, closing, supply, draw, shortage, balance, spendable
  FROM view.fleet_depot WHERE FALSE;
SELECT depot_id, type_id, stock, maximum, bid, ask, unit_draw, bid_quantity, ask_quantity
  FROM view.fleet_depot_listing WHERE FALSE;
SELECT receiver_depot_id, payment_event_index, detail FROM structs.fleet_depot_receipt WHERE FALSE;
SELECT 'structs.fleet_depot_receipt_payment_idx'::regclass;
SELECT guild_id, chain_id, block_height, evidence FROM structs.fleet_depot_skipped WHERE FALSE;
SELECT player_id,connected_p,capacity_limit_p,online FROM view.player_power_v024 WHERE FALSE;
SELECT defending_struct_id, protected_struct_id, in_range, ready, estimated_ready, power_checked FROM view.struct_defender_v024 WHERE FALSE;
SELECT struct_id, action, status, cause, detail FROM structs.struct_lifecycle WHERE FALSE;
DO $$
BEGIN
    IF structs.get_object_type(12) IS DISTINCT FROM 'fleetDepot'
       OR structs.get_object_id('fleetDepot',27) IS DISTINCT FROM '12-27'
       OR structs.get_object_id('struct',41) IS DISTINCT FROM '5-41'
       OR structs.get_object_type(13) IS NOT NULL THEN
        RAISE EXCEPTION 'Invalid Fleet Depot object identifier mapping';
    END IF;
    IF NOT has_table_privilege('structs_indexer','structs.fleet_depot_listing','UPDATE')
       OR NOT has_table_privilege('structs_indexer','structs.fleet_depot_receipt','INSERT')
       OR NOT has_table_privilege('structs_indexer','structs.struct_lifecycle','INSERT')
       OR NOT has_table_privilege('structs_indexer','structs.permission','DELETE')
       OR NOT has_table_privilege('structs_indexer','structs.permission_guild_rank','DELETE')
       OR NOT has_table_privilege('structs_indexer','structs.struct','DELETE') THEN
        RAISE EXCEPTION 'Missing indexer access to depot or lifecycle state';
    END IF;
END $$;
ROLLBACK;
