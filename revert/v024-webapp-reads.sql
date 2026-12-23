-- Revert structs-pg:v024-webapp-reads from pg
BEGIN;
SET LOCAL lock_timeout='5s';

REVOKE SELECT (player_id, kind, struct_id) ON structs.production_slot FROM structs_webapp;
REVOKE SELECT ON view.grid, view.struct_attribute_effective FROM structs_webapp;

COMMIT;
