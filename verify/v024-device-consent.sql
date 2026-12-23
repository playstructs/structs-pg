-- Verify structs-pg:v024-device-consent on pg
BEGIN;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT FROM pg_constraint
        WHERE conrelid = 'structs.player_address_pending'::regclass
          AND conname = 'player_address_pending_proof_context'
          AND contype = 'c' AND convalidated
          AND strpos(pg_get_constraintdef(oid), 'v0.21.0') > 0
          AND strpos(pg_get_constraintdef(oid), 'v0.22.0') > 0
          AND strpos(pg_get_constraintdef(oid), 'v0.24.0') > 0
    ) THEN
        RAISE EXCEPTION 'Missing or invalid pending device consent constraint';
    END IF;
END $$;
ROLLBACK;
