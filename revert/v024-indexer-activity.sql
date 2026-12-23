-- Revert structs-pg:v024-indexer-activity from pg
BEGIN;
SET LOCAL lock_timeout='5s';

REVOKE INSERT ON structs.stat_struct_health, structs.stat_struct_status FROM structs_indexer;
REVOKE SELECT, INSERT, UPDATE ON structs.planet_activity_sequence FROM structs_indexer;

COMMIT;
