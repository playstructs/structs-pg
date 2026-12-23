-- Verify structs-pg:v024-indexer-activity on pg
BEGIN;
SET LOCAL ROLE structs_indexer;

-- Check direct grants even when the installation uses a superuser indexer.
DO $$
DECLARE
    missing record;
BEGIN
    SELECT * INTO missing
    FROM (VALUES
        ('structs.planet_activity_sequence'::regclass, 'SELECT'),
        ('structs.planet_activity_sequence'::regclass, 'INSERT'),
        ('structs.planet_activity_sequence'::regclass, 'UPDATE'),
        ('structs.stat_struct_health'::regclass, 'INSERT'),
        ('structs.stat_struct_status'::regclass, 'INSERT')
    ) AS required(relation, privilege)
    WHERE NOT EXISTS (
        SELECT FROM pg_class c, LATERAL aclexplode(c.relacl) a
        WHERE c.oid=required.relation AND a.grantee=current_user::regrole::oid
          AND a.privilege_type=required.privilege
    );
    IF FOUND THEN
        RAISE EXCEPTION 'missing indexer % grant on %', missing.privilege, missing.relation;
    END IF;
END;
$$;

ROLLBACK;
