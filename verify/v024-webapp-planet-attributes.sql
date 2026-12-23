-- Verify structs-pg:v024-webapp-planet-attributes on pg
BEGIN;
SET LOCAL ROLE structs_webapp;
SELECT id, object_id, object_type, attribute_type, val, updated_at
FROM view.planet_attribute_effective LIMIT 0;

-- A superuser can read the view even without the explicit grant.
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT FROM pg_class c, LATERAL aclexplode(c.relacl) a
        WHERE c.oid='view.planet_attribute_effective'::regclass
          AND a.grantee=current_user::regrole::oid AND a.privilege_type='SELECT'
    ) THEN
        RAISE EXCEPTION 'missing webapp read grant on view.planet_attribute_effective';
    END IF;
END;
$$;

ROLLBACK;
