-- Verify structs-pg:v024-reactor-readiness on pg
BEGIN;
DO $$
DECLARE
    fn regprocedure:='structs.api_player_reactor(text)'::regprocedure;
    src text:=pg_get_functiondef(fn);
BEGIN
    IF strpos(src,$predicate$c.data_ready AND c.protocol IN ('v0.22.0','v0.24.0')$predicate$)=0
       OR strpos(src,$predicate$NOT data_ready OR protocol IS NULL OR protocol NOT IN ('v0.22.0','v0.24.0')$predicate$)=0
       OR NOT EXISTS (SELECT FROM pg_proc p WHERE p.oid=fn AND p.prosecdef
                      AND p.provolatile='s' AND p.proconfig @> ARRAY['search_path=pg_catalog, pg_temp'])
       OR NOT has_function_privilege('structs_webapp',fn,'EXECUTE')
       OR NOT has_function_privilege('structs_indexer',fn,'EXECUTE')
       OR EXISTS (SELECT FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                  WHERE p.oid=fn AND a.grantee=0) THEN
        RAISE EXCEPTION 'unexpected player reactor readiness or privileges';
    END IF;
END $$;
SELECT structs.api_player_reactor('1-0');
ROLLBACK;
