-- Verify structs-pg:v024-depot-ledger
BEGIN;
SELECT 'purchase'::structs.ledger_action,'sale'::structs.ledger_action;
SELECT 'ibc_sent'::structs.ledger_action,'ibc_received'::structs.ledger_action,'ibc_refunded'::structs.ledger_action;
ROLLBACK;
