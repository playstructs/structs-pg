-- Verify structs-pg:v024-depot-history
BEGIN;
DO $$
BEGIN
    IF NOT has_function_privilege('structs_indexer','structs.is_depot_struct(text,structs.ledger_action)','EXECUTE')
       OR structs.is_depot_struct('struct-2','purchase') IS NOT TRUE
       OR structs.unit_display_format(1,'struct-2') IS DISTINCT FROM '1 struct-2'
       OR structs.is_depot_struct('struct-13','sale') IS NOT TRUE
       OR structs.is_depot_struct('struct-2','received') IS NOT FALSE
       OR structs.is_depot_struct('ualpha','sale') IS NOT FALSE
       OR structs.is_depot_struct('struct-2',NULL) IS NOT FALSE
       OR structs.is_depot_struct(NULL,'purchase') IS NOT FALSE
       OR structs.unit_legacy_format(1,'struct-2') IS DISTINCT FROM 1
       OR NOT EXISTS (SELECT FROM pg_proc
                      WHERE oid='structs.api_inventory_address_expected(varchar[],boolean)'::regprocedure
                        AND prosrc ~* 'NOT[[:space:]]+structs[.]is_depot_struct')
       OR NOT EXISTS (SELECT FROM pg_proc
                      WHERE oid='structs.inventory_notify()'::regprocedure
                        AND prosrc ~* 'IF[[:space:]]+structs[.]is_depot_struct') THEN
        RAISE EXCEPTION 'depot history or inventory filter is missing';
    END IF;
END $$;
ROLLBACK;
