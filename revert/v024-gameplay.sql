-- Revert structs-pg:v024-gameplay from pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog;
DO $$
DECLARE
    src text;
    patched text;
    fn regprocedure;
BEGIN
    IF EXISTS (SELECT FROM sync_state.v024_contract) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting v024-gameplay';
    END IF;
    FOREACH fn IN ARRAY ARRAY[
        'structs.planet_activity_attribute()'::regprocedure,
        'structs.planet_activity_players(structs.grass_category,varchar,jsonb)'::regprocedure
    ] LOOP
        src:=pg_get_functiondef(fn);
        patched:=replace(src,'structs.activity_struct_owner(','structs.object_owner(');
        IF src=patched THEN RAISE EXCEPTION 'unexpected activity attribution for %',fn; END IF;
        EXECUTE patched;
    END LOOP;
    src:=pg_get_functiondef('structs.api_work_refresh(bigint,timestamptz)'::regprocedure);
    patched:=replace(src,'SELECT array_agg(t) INTO v_keys FROM (SELECT DISTINCT t',
                         'SELECT array_agg(DISTINCT t) INTO v_keys');
    IF patched=src THEN RAISE EXCEPTION 'unexpected work target aggregation'; END IF;
    src:=patched;
    patched:=replace(src,$new$WHERE d.kind = 'player' AND NOT EXISTS (SELECT FROM structs.production_clock)
                UNION ALL
                SELECT s.struct_id FROM api_work_dirty_tmp d
                  JOIN structs.production_slot s ON s.player_id=d.id
                 WHERE d.kind='player' AND s.job_day IS NOT NULL AND EXISTS (SELECT FROM structs.production_clock)$new$,
                         $old$WHERE d.kind = 'player'$old$);
    IF patched=src THEN RAISE EXCEPTION 'unexpected work player expansion'; END IF;
    src:=patched;
    patched:=replace(src,$new$) k LIMIT 2001) budget;
        IF cardinality(v_keys) > 2000 THEN
            RETURN QUERY SELECT * FROM structs.api_work_refresh_full(p_source_height, p_source_time, FALSE);
            RETURN;
        END IF;$new$,') k;');
    IF patched=src THEN RAISE EXCEPTION 'unexpected work lookup budget'; END IF;
    EXECUTE patched;
END $$;
DROP FUNCTION structs.activity_struct_owner(varchar);
DROP INDEX structs.struct_lifecycle_sale_idx;
COMMIT;
