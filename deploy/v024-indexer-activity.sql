-- Deploy structs-pg:v024-indexer-activity to pg
BEGIN;
SET LOCAL lock_timeout='5s';

-- sync-state reserves a batch with ON CONFLICT DO UPDATE ... RETURNING.
GRANT SELECT, INSERT, UPDATE ON structs.planet_activity_sequence TO structs_indexer;
GRANT INSERT ON structs.stat_struct_health, structs.stat_struct_status TO structs_indexer;

COMMIT;
