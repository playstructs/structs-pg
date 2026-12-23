-- Revert structs-pg:v024-webapp-planet-attributes from pg
BEGIN;
SET LOCAL lock_timeout='5s';

REVOKE SELECT ON view.planet_attribute_effective FROM structs_webapp;

COMMIT;
