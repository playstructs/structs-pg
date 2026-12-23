-- Verify structs-pg:v024-webapp-reads on pg
BEGIN;
SET LOCAL ROLE structs_webapp;
SELECT object_id, attribute_type, val FROM view.grid LIMIT 0;
SELECT object_id, attribute_type, val FROM view.struct_attribute_effective LIMIT 0;
SELECT player_id, kind, struct_id FROM structs.production_slot LIMIT 0;

-- Legacy superusers can read even when an explicit grant is missing.
DO $$
DECLARE
    relation regclass;
    slot CONSTANT regclass := 'structs.production_slot';
    bindings text[];
BEGIN
    FOREACH relation IN ARRAY ARRAY['view.grid'::regclass, 'view.struct_attribute_effective'::regclass, slot] LOOP
        IF relation <> slot AND NOT EXISTS (
            SELECT FROM pg_class c, LATERAL aclexplode(c.relacl) a
            WHERE c.oid=relation AND a.grantee=current_user::regrole::oid AND a.privilege_type='SELECT'
        ) THEN
            RAISE EXCEPTION 'missing webapp read grant on %', relation;
        END IF;
        IF EXISTS (
            SELECT FROM pg_class c, LATERAL aclexplode(c.relacl) a
            WHERE c.oid=relation AND a.grantee IN (0,current_user::regrole::oid)
              AND (a.privilege_type IN ('INSERT','UPDATE','DELETE','TRUNCATE')
                   OR (relation=slot AND a.privilege_type='SELECT'))
        ) OR EXISTS (
            SELECT FROM pg_attribute c, LATERAL aclexplode(c.attacl) a
            WHERE c.attrelid=relation AND a.grantee IN (0,current_user::regrole::oid)
              AND (a.privilege_type IN ('INSERT','UPDATE')
                   OR (relation=slot AND a.grantee=0 AND a.privilege_type='SELECT'))
        ) OR (NOT (SELECT rolsuper FROM pg_roles WHERE rolname=current_user) AND (
            has_table_privilege(current_user,relation,'DELETE,TRUNCATE')
            OR has_any_column_privilege(current_user,relation,'INSERT,UPDATE')
        )) THEN
            RAISE EXCEPTION 'unexpected webapp grants on %', relation;
        END IF;
    END LOOP;

    SELECT array_agg(c.attname::text ORDER BY c.attname) INTO bindings
    FROM pg_attribute c, LATERAL aclexplode(c.attacl) a
    WHERE c.attrelid=slot AND a.grantee=current_user::regrole::oid AND a.privilege_type='SELECT';
    IF bindings IS DISTINCT FROM ARRAY['kind','player_id','struct_id'] THEN
        RAISE EXCEPTION 'unexpected webapp production slot columns: %', bindings;
    END IF;
END;
$$;
ROLLBACK;
