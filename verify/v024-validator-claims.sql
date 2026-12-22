-- Verify structs-pg:v024-validator-claims on pg
BEGIN;
DO $$
BEGIN
    IF NOT has_function_privilege('structs_indexer','structs.api_inventory_current_claims(varchar[])','EXECUTE')
       OR EXISTS (SELECT FROM structs.api_inventory_current_claims(
           ARRAY['structsvaloper1'||repeat('q',38),'STRUCTSVALOPER1'||repeat('Q',38)]::varchar[]))
       OR (SELECT count(*) FROM structs.api_inventory_current_claims(
           ARRAY['structs1'||repeat('q',38)]::varchar[]))<>2 THEN
        RAISE EXCEPTION 'unexpected validator and delegator projection rules';
    END IF;
    IF EXISTS (SELECT FROM structs.api_refresh_state
               WHERE model='inventory' AND inventory_authority='current-claims-v1')
       AND EXISTS (SELECT FROM structs.api_inventory
                   WHERE owner_type='address' AND denom IN ('ualpha.infused','ualpha.defusing')
                     AND (owner_id LIKE 'structsvaloper1%' OR owner_id LIKE 'STRUCTSVALOPER1%')) THEN
        RAISE EXCEPTION 'operator claims remain in the current delegator projection';
    END IF;
END $$;
ROLLBACK;
