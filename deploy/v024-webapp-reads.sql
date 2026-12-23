-- Deploy structs-pg:v024-webapp-reads to pg
BEGIN;
SET LOCAL lock_timeout='5s';

GRANT SELECT ON view.grid, view.struct_attribute_effective TO structs_webapp;
-- A replacement rig shares the daily cooldown but did not earn the payout.
-- Only the binding is needed to distinguish the two rigs.
GRANT SELECT (player_id, kind, struct_id) ON structs.production_slot TO structs_webapp;

COMMIT;
