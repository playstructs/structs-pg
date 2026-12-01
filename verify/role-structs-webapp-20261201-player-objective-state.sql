-- Verify structs-pg:role-structs-webapp-20261201-player-objective-state on pg

BEGIN;

    DO $$
    DECLARE
        granted integer;
        deletes integer;
    BEGIN
        SELECT count(*) FILTER (WHERE acl.privilege_type IN ('SELECT', 'INSERT', 'UPDATE')),
               count(*) FILTER (WHERE acl.privilege_type = 'DELETE')
          INTO granted, deletes
          FROM pg_class c
          CROSS JOIN LATERAL aclexplode(c.relacl) acl
         WHERE c.oid = 'structs.player_objective_state'::regclass
           AND acl.grantee = 'structs_webapp'::regrole;

        IF granted <> 3 THEN
            RAISE EXCEPTION 'structs_webapp lacks SELECT, INSERT, UPDATE on structs.player_objective_state';
        END IF;

        IF deletes <> 0 THEN
            RAISE EXCEPTION 'structs_webapp must not DELETE from structs.player_objective_state';
        END IF;
    END
    $$;

ROLLBACK;
