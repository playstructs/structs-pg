-- Verify structs-pg:v024-indexer-runtime on pg
BEGIN;
SET LOCAL ROLE structs_indexer;

-- Check the actual ACLs. A superuser would pass has_table_privilege even
-- with every grant missing. Include the earlier reads the upserts use.
DO $$
DECLARE
    missing record;
BEGIN
    WITH required(relations, privileges) AS (VALUES
        ('structs.agreement structs.allocation structs.grid structs.guild structs.player
          structs.provider structs.reactor structs.substation structs.fleet structs.infusion',
          'SELECT INSERT UPDATE DELETE'),
        ('structs.address_tag structs.guild_membership_application structs.planet_attribute
          structs.planet_raid structs.player_address structs.player_address_activity
          structs.struct_type structs.current_block sync_state.sync_cursor sync_state.block_log
          sync_state.genesis_log sync_state.handler_error_log sync_state.unknown_event_log
          sync_state.raw_blocks', 'SELECT INSERT UPDATE'),
        ('structs.guild_meta', 'SELECT'),
        ('structs.planet_activity_player_drift sync_state.verification_report', 'INSERT'),
        ('sync_state.raw_tx_results sync_state.raw_events sync_state.raw_attributes', 'SELECT INSERT DELETE'),
        ('sync_state.handler_error_log_id_seq', 'USAGE')
    ), expected AS (
        SELECT rel::regclass, privilege FROM required,
            LATERAL regexp_split_to_table(relations, '\s+') rel,
            LATERAL string_to_table(privileges, ' ') privilege
        UNION ALL
        SELECT stat_table::regclass, privilege FROM structs.stat_rollup_metric,
            LATERAL string_to_table('SELECT INSERT', ' ') privilege
    )
    SELECT * INTO missing FROM expected e WHERE NOT EXISTS (
        SELECT FROM pg_class c, LATERAL aclexplode(c.relacl) a
        WHERE c.oid=e.rel AND a.grantee=current_user::regrole::oid
          AND a.privilege_type=e.privilege
    );
    IF FOUND THEN
        RAISE EXCEPTION 'missing indexer % grant on %', missing.privilege, missing.rel;
    END IF;
    IF NOT EXISTS (
        SELECT FROM pg_database d, LATERAL aclexplode(d.datacl) a
        WHERE d.datname=current_database() AND a.grantee=current_user::regrole::oid
          AND a.privilege_type='TEMPORARY'
    ) THEN
        RAISE EXCEPTION 'missing indexer TEMPORARY grant';
    END IF;
END;
$$;

ROLLBACK;
