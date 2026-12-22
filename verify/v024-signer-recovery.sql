-- Verify structs-pg:v024-signer-recovery
BEGIN;
DO $$
DECLARE f regprocedure:='signer.v024_replace_unsent_proxy()'::regprocedure;
BEGIN
    IF NOT EXISTS (
        SELECT FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid
        WHERE t.tgrelid='signer.tx_submission'::regclass AND t.tgfoid=f AND t.tgenabled='O'
            AND p.prosecdef AND p.proconfig @> ARRAY['search_path=pg_catalog, pg_temp']
    ) OR EXISTS (
        SELECT FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
        WHERE p.oid=f AND a.grantee<>p.proowner
    ) OR EXISTS (
        SELECT FROM pg_class c, LATERAL aclexplode(coalesce(c.relacl,acldefault('r',c.relowner))) a
        WHERE c.oid='signer.v024_proxy_replacement'::regclass AND a.grantee<>c.relowner
          AND (a.grantee<>'structs_tsa'::regrole OR a.privilege_type<>'SELECT' OR a.is_grantable)
    )
      OR has_function_privilege('structs_tsa',f,'EXECUTE')
      OR NOT has_table_privilege('structs_tsa','signer.v024_proxy_replacement','SELECT')
      OR has_table_privilege('structs_tsa','signer.v024_proxy_replacement','INSERT,UPDATE,DELETE')
      OR EXISTS (SELECT FROM pg_roles WHERE rolname='structs_webapp' AND NOT rolsuper
          AND (has_function_privilege(oid,f,'EXECUTE')
               OR has_table_privilege(oid,'signer.v024_proxy_replacement','SELECT,INSERT,UPDATE,DELETE')))
    THEN RAISE EXCEPTION 'unexpected signup recovery privileges or trigger'; END IF;
END $$;
ROLLBACK;
