-- Verify structs-pg:v024-gameplay on pg
BEGIN;
SELECT 'structs.struct_lifecycle_sale_idx'::regclass;
DO $$
DECLARE src text;
BEGIN
    IF NOT has_table_privilege('structs_indexer','structs.planet_activity','SELECT')
       OR NOT has_table_privilege('structs_indexer','structs.planet_activity','INSERT')
       OR NOT has_function_privilege('structs_indexer','structs.activity_struct_owner(varchar)','EXECUTE')
       OR pg_get_functiondef('structs.planet_activity_attribute()'::regprocedure)
           NOT LIKE '%structs.activity_struct_owner(NEW.detail%'
       OR regexp_count(pg_get_functiondef(
           'structs.planet_activity_players(structs.grass_category,varchar,jsonb)'::regprocedure),
           'structs[.]activity_struct_owner')<>3 THEN
        RAISE EXCEPTION 'incomplete sold-hull attribution';
    END IF;
    src:=pg_get_functiondef('structs.api_work_refresh(bigint,timestamptz)'::regprocedure);
    IF src NOT LIKE '%JOIN structs.production_slot s ON s.player_id=d.id%'
       OR src NOT LIKE '%LIMIT 2001) budget;%'
       OR src NOT LIKE '%IF cardinality(v_keys) > 2000 THEN%' THEN
        RAISE EXCEPTION 'missing expanded work budget';
    END IF;
END $$;
ROLLBACK;
