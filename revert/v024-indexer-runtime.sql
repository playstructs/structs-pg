-- Revert structs-pg:v024-indexer-runtime from pg
BEGIN;
SET LOCAL lock_timeout='5s';

REVOKE SELECT, INSERT, UPDATE, DELETE ON
    structs.agreement, structs.allocation, structs.grid, structs.guild,
    structs.player, structs.provider, structs.reactor, structs.substation
    FROM structs_indexer;
REVOKE INSERT, UPDATE, DELETE ON structs.fleet, structs.infusion FROM structs_indexer;
REVOKE SELECT, INSERT, UPDATE ON
    structs.address_tag, structs.guild_membership_application, structs.planet_attribute,
    structs.planet_raid, structs.player_address, structs.player_address_activity
    FROM structs_indexer;
REVOKE INSERT, UPDATE ON structs.struct_type, structs.current_block, sync_state.sync_cursor
    FROM structs_indexer;
REVOKE SELECT ON structs.guild_meta FROM structs_indexer;
REVOKE INSERT ON structs.planet_activity_player_drift FROM structs_indexer;

REVOKE SELECT, INSERT ON
    structs.stat_capacity, structs.stat_connection_capacity, structs.stat_connection_count,
    structs.stat_fuel, structs.stat_load, structs.stat_ore, structs.stat_power,
    structs.stat_structs_load FROM structs_indexer;
REVOKE SELECT ON structs.stat_struct_health, structs.stat_struct_status FROM structs_indexer;

REVOKE SELECT, INSERT, UPDATE ON
    sync_state.block_log, sync_state.genesis_log, sync_state.handler_error_log,
    sync_state.unknown_event_log, sync_state.raw_blocks FROM structs_indexer;
REVOKE USAGE ON SEQUENCE sync_state.handler_error_log_id_seq FROM structs_indexer;
REVOKE SELECT, INSERT, DELETE ON
    sync_state.raw_tx_results, sync_state.raw_events, sync_state.raw_attributes
    FROM structs_indexer;
REVOKE INSERT ON sync_state.verification_report FROM structs_indexer;

DO $$
BEGIN
    EXECUTE format('REVOKE TEMPORARY ON DATABASE %I FROM structs_indexer', current_database());
END;
$$;
COMMIT;
