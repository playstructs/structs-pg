-- Deploy structs-pg:v024-indexer-runtime to pg
BEGIN;
SET LOCAL lock_timeout='5s';

-- Native entity handlers, including EventDelete. Preserve the earlier
-- read grants on fleet, infusion, struct_type and the two watermarks.
GRANT SELECT, INSERT, UPDATE, DELETE ON
    structs.agreement, structs.allocation, structs.grid, structs.guild,
    structs.player, structs.provider, structs.reactor, structs.substation
    TO structs_indexer;
GRANT INSERT, UPDATE, DELETE ON structs.fleet, structs.infusion TO structs_indexer;
GRANT SELECT, INSERT, UPDATE ON
    structs.address_tag, structs.guild_membership_application, structs.planet_attribute,
    structs.planet_raid, structs.player_address, structs.player_address_activity
    TO structs_indexer;
GRANT INSERT, UPDATE ON structs.struct_type, structs.current_block, sync_state.sync_cursor
    TO structs_indexer;
GRANT SELECT ON structs.guild_meta TO structs_indexer;
GRANT INSERT ON structs.planet_activity_player_drift TO structs_indexer;

-- COPY appends samples. Verification reads each metric, including the
-- two streams with INSERT granted by v024-indexer-activity.
GRANT SELECT, INSERT ON
    structs.stat_capacity, structs.stat_connection_capacity, structs.stat_connection_count,
    structs.stat_fuel, structs.stat_load, structs.stat_ore, structs.stat_power,
    structs.stat_structs_load TO structs_indexer;
GRANT SELECT ON structs.stat_struct_health, structs.stat_struct_status TO structs_indexer;

-- The raw mirror upserts blocks and replaces their child rows by height.
GRANT SELECT, INSERT, UPDATE ON
    sync_state.block_log, sync_state.genesis_log, sync_state.handler_error_log,
    sync_state.unknown_event_log, sync_state.raw_blocks TO structs_indexer;
GRANT USAGE ON SEQUENCE sync_state.handler_error_log_id_seq TO structs_indexer;
GRANT SELECT, INSERT, DELETE ON
    sync_state.raw_tx_results, sync_state.raw_events, sync_state.raw_attributes
    TO structs_indexer;
GRANT INSERT ON sync_state.verification_report TO structs_indexer;

-- Activation snapshots and work refreshes stage rows in temporary tables.
DO $$
BEGIN
    EXECUTE format('GRANT TEMPORARY ON DATABASE %I TO structs_indexer', current_database());
END;
$$;
COMMIT;
