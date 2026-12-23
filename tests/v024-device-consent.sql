-- Disposable Sqitch database only. Exercise the webapp's activation-code path.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL ROLE structs_webapp;

INSERT INTO structs.player_address_activation_code(player_id,code,logged_in_address)
VALUES ('1-990980','v024-consent','fixture-approver');
INSERT INTO structs.player_address_pending(
    code,activation_id,address,signature,pubkey,player_id,guild_id,
    proof_chain_id,proof_protocol,proof_nonce,proof_height,proof_timeout_height
)
SELECT code,activation_id,'fixture-device','signature','pubkey',player_id,'0-990980',
       'structstestnet-111','v0.24.0',18446744073709551615,4796000,0
FROM structs.player_address_activation_code WHERE code='v024-consent';

DO $$
DECLARE
    invalid RECORD;
    failed_check TEXT;
BEGIN
    IF (SELECT rolsuper FROM pg_roles WHERE rolname=current_user) THEN
        RAISE EXCEPTION 'requires non-superuser webapp role';
    END IF;
    IF NOT EXISTS (SELECT FROM structs.player_address_pending
                   WHERE code='v024-consent' AND proof_nonce=18446744073709551615) THEN
        RAISE EXCEPTION 'v0.24.0 consent missing or nonce lost precision';
    END IF;
    FOR invalid IN SELECT * FROM (VALUES
        ('v0.24.0',NULL,0), ('v0.24.0',-1,0), ('v0.24.0',0.1,0),
        ('v0.24.0',18446744073709551616,0), ('v0.24.0',0,1),
        ('v0.24.0',0,NULL), ('unknown',0,0)
    ) AS cases(protocol,nonce,timeout_height) LOOP
        BEGIN
            UPDATE structs.player_address_pending
            SET proof_protocol=invalid.protocol, proof_nonce=invalid.nonce,
                proof_timeout_height=invalid.timeout_height
            WHERE code='v024-consent';
            RAISE EXCEPTION 'accepted invalid device consent %', invalid;
        EXCEPTION WHEN check_violation THEN
            GET STACKED DIAGNOSTICS failed_check = CONSTRAINT_NAME;
            IF failed_check <> 'player_address_pending_proof_context' THEN RAISE; END IF;
        END;
    END LOOP;
    UPDATE structs.player_address_pending SET proof_nonce=0 WHERE code='v024-consent';
    DELETE FROM structs.player_address_activation_code WHERE code='v024-consent';
    IF EXISTS (SELECT FROM structs.player_address_pending WHERE code='v024-consent') THEN
        RAISE EXCEPTION 'expired activation retained its v0.24.0 consent';
    END IF;
END $$;
ROLLBACK;
