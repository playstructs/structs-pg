-- Revert structs-pg:v024-reactor-readiness from pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;
DO $$
DECLARE
    src text:=pg_get_functiondef('structs.api_player_reactor(text)'::regprocedure);
    patched text;
BEGIN
    IF EXISTS (SELECT FROM sync_state.v024_contract) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting v024-reactor-readiness';
    END IF;
    patched:=replace(src,$new$c.data_ready AND c.protocol IN ('v0.22.0','v0.24.0')$new$,
                         $old$c.data_ready AND c.protocol='v0.22.0'$old$);
    IF patched=src THEN RAISE EXCEPTION 'unexpected player reactor readiness predicate'; END IF;
    src:=patched;
    patched:=replace(src,$new$NOT data_ready OR protocol IS NULL OR protocol NOT IN ('v0.22.0','v0.24.0')$new$,
                         $old$NOT data_ready OR protocol IS DISTINCT FROM 'v0.22.0'$old$);
    IF patched=src THEN RAISE EXCEPTION 'unexpected player reactor diagnostic predicate'; END IF;
    EXECUTE patched;
END $$;
COMMIT;
