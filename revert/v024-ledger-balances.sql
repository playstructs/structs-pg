-- Revert structs-pg:v024-ledger-balances from pg
BEGIN;
SET LOCAL lock_timeout='5s';
DO $$
BEGIN
    IF EXISTS (SELECT FROM sync_state.v024_contract) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting v024-ledger-balances';
    END IF;
END $$;
CREATE OR REPLACE VIEW view.reactor_inventory AS
SELECT r.id, r.validator,
       sum(CASE WHEN l.direction='debit' THEN -l.amount ELSE l.amount END) AS balance,
       CASE l.denom WHEN 'ore' THEN 'ore' ELSE substring(l.denom,2) END AS denom
FROM structs.reactor r LEFT JOIN structs.ledger l ON l.address=r.validator
GROUP BY r.id,r.validator,l.denom;
COMMIT;
