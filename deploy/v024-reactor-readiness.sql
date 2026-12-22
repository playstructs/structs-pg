-- Deploy structs-pg:v024-reactor-readiness to pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- The player reactor uses native positions for both indexed protocols.
-- api_readiness checks the clock and event coverage at activation. Retain
-- the function identity, grants, ownership checks and native evidence rules.
DO $$
DECLARE
    src text:=pg_get_functiondef('structs.api_player_reactor(text)'::regprocedure);
    patched text;
BEGIN
    patched:=replace(src,$old$c.data_ready AND c.protocol='v0.22.0'$old$,
                         $new$c.data_ready AND c.protocol IN ('v0.22.0','v0.24.0')$new$);
    IF patched=src THEN RAISE EXCEPTION 'unexpected player reactor readiness predicate'; END IF;
    src:=patched;
    patched:=replace(src,$old$NOT data_ready OR protocol IS DISTINCT FROM 'v0.22.0'$old$,
                         $new$NOT data_ready OR protocol IS NULL OR protocol NOT IN ('v0.22.0','v0.24.0')$new$);
    IF patched=src THEN RAISE EXCEPTION 'unexpected player reactor diagnostic predicate'; END IF;
    EXECUTE patched;
END $$;
COMMIT;
