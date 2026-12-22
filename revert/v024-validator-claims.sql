-- Revert structs-pg:v024-validator-claims from pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;
SELECT pg_advisory_xact_lock(hashtext('structs.api_work_refresh'));

DO $$
BEGIN
    IF EXISTS (SELECT FROM sync_state.v024_contract) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting v024-validator-claims';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION structs.api_inventory_current_claims(p_addresses VARCHAR[])
RETURNS TABLE(address VARCHAR,denom TEXT,balance NUMERIC)
LANGUAGE sql STABLE AS $BODY$
    WITH chain AS (
        SELECT min(chain_id) AS id FROM sync_state.sync_cursor HAVING count(*)=1
    ), claims AS (
        SELECT a.address,n.bonded,n.unbonding,
               COALESCE(g.fuel,0) AS generator_fuel,COALESCE(g.unknown,FALSE) AS generator_unknown
        FROM (SELECT DISTINCT unnest(p_addresses) AS address) a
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

-- Restore the former implicit claim candidates from history.
INSERT INTO structs.api_inventory(owner_type,owner_id,denom,balance)
SELECT 'address',c.address,c.denom,c.balance
FROM structs.api_inventory_current_claims(ARRAY(
    SELECT DISTINCT address FROM structs.ledger
    WHERE denom IN ('ualpha.infused','ualpha.defusing')
      AND (address LIKE 'structsvaloper1%' OR address LIKE 'STRUCTSVALOPER1%')
      AND EXISTS (SELECT FROM structs.api_refresh_state
                  WHERE model='inventory' AND inventory_authority='current-claims-v1')
)) c
ON CONFLICT DO NOTHING;
COMMIT;
