-- Revert structs-pg:v024-depot-ledger
BEGIN;
-- PostgreSQL cannot remove an individual enum label. Retain the labels
-- to preserve historical ledger entries and avoid a hypertable rewrite.
COMMIT;
