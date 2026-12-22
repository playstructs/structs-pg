-- Deploy structs-pg:v024-validator-claims to pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;
SELECT pg_advisory_xact_lock(hashtext('structs.api_work_refresh'));

-- The other side of a delegation is a validator, not a delegator.
-- Operator history belongs to the ledger and view.reactor_inventory.
-- Apply the exclusion before either claim lookup, for incremental refresh,
-- scoped repair and full reconciliation. Missing wallet evidence stays NULL.
CREATE OR REPLACE FUNCTION structs.api_inventory_current_claims(p_addresses VARCHAR[])
RETURNS TABLE(address VARCHAR,denom TEXT,balance NUMERIC)
LANGUAGE sql STABLE AS $BODY$
    WITH chain AS (
        SELECT min(chain_id) AS id FROM sync_state.sync_cursor HAVING count(*)=1
    ), claims AS (
        SELECT a.address,n.bonded,n.unbonding,
               COALESCE(g.fuel,0) AS generator_fuel,COALESCE(g.unknown,FALSE) AS generator_unknown
        FROM (
            SELECT DISTINCT u.address FROM unnest(p_addresses) u(address)
            WHERE u.address NOT LIKE 'structsvaloper1%' AND u.address NOT LIKE 'STRUCTSVALOPER1%'
        ) a
        LEFT JOIN chain c ON TRUE
        LEFT JOIN sync_state.native_staking_claim n ON n.chain_id=c.id AND n.address=a.address
        LEFT JOIN LATERAL (
            SELECT SUM(i.fuel_p) AS fuel,bool_or(i.fuel_p IS NULL) AS unknown
            FROM structs.infusion i WHERE i.address=a.address AND i.destination_type='struct'
            -- Disabled generators retain fuel. Only actual deletion removes it.
        ) g ON TRUE
    )
    SELECT c.address,'ualpha.infused',
           CASE WHEN NOT c.generator_unknown THEN c.bonded+c.generator_fuel END FROM claims c
    UNION ALL
    SELECT c.address,'ualpha.defusing',c.unbonding FROM claims c;
$BODY$;

-- Retire only unknown synthetic address rows under current-claims authority.
-- Ledger mode must retain the operator side of historical movement totals.
DELETE FROM structs.api_inventory
WHERE owner_type='address' AND denom IN ('ualpha.infused','ualpha.defusing')
  AND balance IS NULL AND (owner_id LIKE 'structsvaloper1%' OR owner_id LIKE 'STRUCTSVALOPER1%')
  AND EXISTS (SELECT FROM structs.api_refresh_state
              WHERE model='inventory' AND inventory_authority='current-claims-v1');
COMMIT;
