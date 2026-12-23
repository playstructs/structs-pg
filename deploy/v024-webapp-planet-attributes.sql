-- Deploy structs-pg:v024-webapp-planet-attributes to pg
BEGIN;
SET LOCAL lock_timeout='5s';

GRANT SELECT ON view.planet_attribute_effective TO structs_webapp;

COMMIT;
