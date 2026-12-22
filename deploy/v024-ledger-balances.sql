-- Deploy structs-pg:v024-ledger-balances to pg
BEGIN;
SET LOCAL lock_timeout='5s';

-- Keep the existing display units and column types. Converting each
-- movement first loses fractional credits and debits independently.
CREATE OR REPLACE VIEW view.reactor_inventory AS
SELECT r.id, r.validator,
       structs.unit_legacy_format(
           sum(CASE WHEN l.direction='debit' THEN -l.amount_p ELSE l.amount_p END),
           l.denom) AS balance,
       CASE l.denom WHEN 'ore' THEN 'ore' ELSE substring(l.denom,2) END AS denom
FROM structs.reactor r LEFT JOIN structs.ledger l ON l.address=r.validator
GROUP BY r.id,r.validator,l.denom;

COMMIT;
