-- Deploy structs-pg:v024-depot-ledger
BEGIN;
SET LOCAL lock_timeout='5s';
-- The bank transfer remains the sole source of both ledger entries.
ALTER TYPE structs.ledger_action ADD VALUE IF NOT EXISTS 'purchase';
ALTER TYPE structs.ledger_action ADD VALUE IF NOT EXISTS 'sale';
ALTER TYPE structs.ledger_action ADD VALUE IF NOT EXISTS 'ibc_sent';
ALTER TYPE structs.ledger_action ADD VALUE IF NOT EXISTS 'ibc_received';
ALTER TYPE structs.ledger_action ADD VALUE IF NOT EXISTS 'ibc_refunded';
COMMIT;
