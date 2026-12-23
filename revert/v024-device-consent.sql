-- Revert structs-pg:v024-device-consent from pg
BEGIN;
SET LOCAL lock_timeout = '5s';

-- Keep a new activation from racing the check and constraint replacement.
LOCK TABLE structs.player_address_pending IN ACCESS EXCLUSIVE MODE;
DO $$
BEGIN
    IF EXISTS (SELECT FROM structs.player_address_pending WHERE proof_protocol = 'v0.24.0') THEN
        RAISE EXCEPTION 'Pending v0.24.0 device consents must finish or expire before reverting';
    END IF;
END $$;

ALTER TABLE structs.player_address_pending
    DROP CONSTRAINT player_address_pending_proof_context,
    ADD CONSTRAINT player_address_pending_proof_context CHECK (
        (player_id IS NULL AND guild_id IS NULL AND proof_chain_id IS NULL
            AND proof_protocol IS NULL AND proof_nonce IS NULL AND proof_height IS NULL
            AND proof_timeout_height IS NULL)
        OR
        (player_id IS NOT NULL AND player_id ~ '^1-[1-9][0-9]*$'
            AND guild_id IS NOT NULL AND guild_id ~ '^0-[1-9][0-9]*$'
            AND proof_chain_id IS NOT NULL AND proof_chain_id <> ''
            AND proof_protocol IS NOT NULL
            AND proof_height IS NOT NULL AND proof_height BETWEEN 1 AND 9007199254740991
            AND proof_height = trunc(proof_height)
            AND proof_timeout_height IS NOT NULL
            AND proof_timeout_height = trunc(proof_timeout_height)
            AND (
                (proof_protocol = 'v0.21.0' AND proof_nonce IS NULL
                    AND proof_timeout_height BETWEEN proof_height AND 9007199254740991)
                OR
                (proof_protocol = 'v0.22.0' AND proof_nonce IS NOT NULL
                    AND proof_nonce = trunc(proof_nonce)
                    AND proof_nonce BETWEEN 0 AND 18446744073709551615 AND proof_timeout_height = 0)
            ))
    );
COMMIT;
