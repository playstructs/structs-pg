-- Deploy structs-pg:v024-signer-registration
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- A retired queue row is definitive only if it was never claimed or signed.
-- Retain all historical registration checks. The original and replacement
-- proofs each use the protocol at their own source heights. They can differ
-- only on forward progress, with the same chain, player, key and grant.
-- Also catch a protocol change between reading proof context and enqueue.

-- Replace in place so existing dependencies, ownership and grants survive.
-- Require each overload before CREATE OR REPLACE can assign default grants.
DO $check$
BEGIN
    PERFORM 'signer.registration_failed_v022(integer)'::regprocedure,
            'signer.account_registration_ready_v022(integer,integer)'::regprocedure,
            'signer.account_registration_guard_v022()'::regprocedure,
            'signer.create_address_registration_v022(character varying,character varying,character varying,character varying,character varying,numeric,jsonb)'::regprocedure;
END $check$;

CREATE OR REPLACE FUNCTION signer.registration_failed_v022(_tx_id integer)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
    SELECT EXISTS (SELECT 1 FROM signer.tx_submission WHERE tx_id=_tx_id
        AND (state='cancelled' OR (state='rejected' AND check_tx->>'code'<>'0')
            OR (state='committed' AND deliver_tx->>'code'<>'0')))
        OR EXISTS (SELECT 1 FROM signer.tx_unsent_abort WHERE tx_id=_tx_id)
        OR EXISTS (
            SELECT FROM signer.v024_retirement r JOIN signer.tx t ON t.id=r.tx_id
            WHERE r.tx_id=_tx_id AND t.contract='v022-1' AND t.command='address-register'
              AND t.prepared_height<4796000 AND t.status='error'
              AND t.claim_token IS NULL AND t.account_id IS NULL
              AND NOT EXISTS (SELECT FROM signer.tx_submission s WHERE s.tx_id=t.id)
        );
$function$;

CREATE OR REPLACE FUNCTION signer.account_registration_ready_v022(_account_id integer, _tx_id integer)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM signer.account a JOIN signer.role r ON r.id=a.role_id AND r.status='ready'
        JOIN signer.account_registration h ON h.account_id=a.id AND h.tx_id=a.registration_tx_id
        JOIN signer.tx_registration_proof p ON p.tx_id=h.tx_id AND p.address=a.address AND p.player_id=r.player_id
        JOIN signer.tx_submission s ON s.tx_id=p.tx_id AND s.chain_id=p.chain_id
        JOIN structs.player_address pa ON pa.address=p.address AND pa.status='approved' AND pa.player_id=p.player_id
        JOIN structs.player player ON player.id=pa.player_id
        JOIN structs.permission permission ON permission.id='8-' || p.address || '@0' AND permission.val=p.permissions
        CROSS JOIN structs.api_readiness(ARRAY[]::TEXT[]) context
        WHERE a.id=_account_id AND p.tx_id=_tx_id AND s.state='committed' AND s.deliver_tx->>'code'='0'
            AND s.request->'registration_proof'=signer.REGISTRATION_PROOF_V022(p.tx_id)
            AND context.data_ready AND context.chain_id=p.chain_id AND context.protocol=signer.protocol_at(context.chain_id,context.indexed_height::numeric)
            AND p.protocol=signer.protocol_at(p.chain_id,p.source_height)
            AND context.indexed_height::bigint>=(s.deliver_tx->>'height')::bigint
            AND NOT EXISTS (SELECT 1 FROM structs.vault v WHERE v.address=p.address)
    );
$function$;

CREATE OR REPLACE FUNCTION signer.account_registration_guard_v022()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _proof signer.tx_registration_proof%ROWTYPE; _previous signer.tx_registration_proof%ROWTYPE;
BEGIN
    IF TG_OP='INSERT' THEN
        IF NEW.registration_tx_id IS NOT NULL THEN
            RAISE EXCEPTION 'managed registration must begin with a generated account' USING ERRCODE='55000';
        END IF;
        RETURN NEW;
    END IF;
    IF OLD.registration_tx_id IS NULL AND NEW.registration_tx_id IS NULL THEN RETURN NEW; END IF;
    IF OLD.registration_tx_id IS NOT NULL AND (NEW.id IS DISTINCT FROM OLD.id
        OR NEW.role_id IS DISTINCT FROM OLD.role_id OR NEW.address IS DISTINCT FROM OLD.address
        OR NEW.registration_tx_id IS NULL) THEN
        RAISE EXCEPTION 'managed account identity and registration history cannot be detached' USING ERRCODE='55000';
    END IF;
    IF NEW.registration_tx_id IS DISTINCT FROM OLD.registration_tx_id THEN
        SELECT * INTO _proof FROM signer.tx_registration_proof WHERE tx_id=NEW.registration_tx_id;
        IF NOT FOUND OR _proof.address IS DISTINCT FROM NEW.address
            OR NOT EXISTS (SELECT 1 FROM signer.role WHERE id=NEW.role_id AND status='ready' AND player_id=_proof.player_id)
            OR NOT EXISTS (SELECT 1 FROM signer.tx WHERE id=NEW.registration_tx_id AND status='pending' AND claim_token IS NULL)
            OR NOT signer.REGISTRATION_CONTEXT_CHECK(NEW.registration_tx_id)
            OR NEW.status IS DISTINCT FROM 'pending'::structs.signer_account_status THEN
            RAISE EXCEPTION 'managed registration link does not match its queued proof and role' USING ERRCODE='55000';
        END IF;
        IF OLD.registration_tx_id IS NULL THEN
            IF OLD.status IS DISTINCT FROM 'generating'::structs.signer_account_status
                OR NEW.id IS DISTINCT FROM OLD.id OR NEW.role_id IS DISTINCT FROM OLD.role_id
                OR (OLD.address IS NOT NULL AND OLD.address IS DISTINCT FROM NEW.address) THEN
                RAISE EXCEPTION 'managed registration requires its original generated account' USING ERRCODE='55000';
            END IF;
        ELSE
            -- Serialize against a worker resolving the preceding request.
            PERFORM 1 FROM signer.tx WHERE id=OLD.registration_tx_id FOR UPDATE;
            SELECT * INTO _previous FROM signer.tx_registration_proof WHERE tx_id=OLD.registration_tx_id;
            IF OLD.status IS DISTINCT FROM 'pending'::structs.signer_account_status
                OR NOT signer.REGISTRATION_FAILED_V022(OLD.registration_tx_id)
                OR (_proof.signing_player_id,_proof.player_id,_proof.address,_proof.pubkey,_proof.permissions,_proof.chain_id)
                    IS DISTINCT FROM (_previous.signing_player_id,_previous.player_id,_previous.address,_previous.pubkey,_previous.permissions,_previous.chain_id)
                OR _proof.protocol IS DISTINCT FROM signer.protocol_at(_proof.chain_id,_proof.source_height)
                OR _previous.protocol IS DISTINCT FROM signer.protocol_at(_previous.chain_id,_previous.source_height)
                OR _proof.proof_nonce<_previous.proof_nonce OR _proof.source_height<_previous.source_height
                OR _proof.source_height<COALESCE((SELECT (deliver_tx->>'height')::bigint FROM signer.tx_submission WHERE tx_id=_previous.tx_id),0) THEN
                RAISE EXCEPTION 'registration renewal requires a definitive failure and fresh context for the same key and grant' USING ERRCODE='55000';
            END IF;
        END IF;
        INSERT INTO signer.account_registration(tx_id,account_id,previous_tx_id)
        VALUES(NEW.registration_tx_id,NEW.id,OLD.registration_tx_id);
    ELSIF OLD.status='pending' THEN
        IF NEW.status IS DISTINCT FROM 'pending'::structs.signer_account_status
            AND (NEW.status IS DISTINCT FROM 'available'::structs.signer_account_status
                OR NOT signer.ACCOUNT_REGISTRATION_READY_V022(OLD.id,OLD.registration_tx_id)) THEN
            RAISE EXCEPTION 'managed account requires confirmed registration and matching indexed ownership and permissions' USING ERRCODE='55000';
        END IF;
    ELSIF OLD.status IN ('available','signing') THEN
        -- An active key may later lose permission. Current claim authorization
        -- handles that; releasing a terminal submission must still succeed.
        IF NEW.status IS NULL OR NEW.status NOT IN ('available','signing') THEN
            RAISE EXCEPTION 'active managed account cannot return to registration' USING ERRCODE='55000';
        END IF;
    ELSE
        RAISE EXCEPTION 'invalid linked managed account state' USING ERRCODE='55000';
    END IF;
    RETURN NEW;
END
$function$;

CREATE OR REPLACE FUNCTION signer.create_address_registration_v022(_signing_player_id character varying, _player_id character varying, _address character varying, _pubkey character varying, _signature character varying, _permissions numeric, _proof_context jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
DECLARE _proof JSONB; _tx JSONB;
BEGIN
    _proof := signer.REGISTRATION_CONTEXT(_player_id,_address,_pubkey,_signature,_permissions,_proof_context);
    IF NOT EXISTS (SELECT 1 FROM structs.player WHERE id=_player_id)
        OR EXISTS (SELECT 1 FROM structs.player_address WHERE address=_address AND status='approved')
        OR EXISTS (SELECT 1 FROM structs.vault WHERE address=_address) THEN
        RAISE EXCEPTION 'registration target is absent or address already belongs to an owner' USING ERRCODE='22023';
    END IF;
    _tx := signer.CREATE_TRANSACTION_V022(_signing_player_id,_player_id,'structs','address-register',
        jsonb_build_array(_player_id,_address,_proof->>'pubkey',_proof->>'signature',_proof->>'permissions'),
        '{}'::jsonb,jsonb_build_array(jsonb_build_object('check_type','object','object_id',_player_id,'permission',_permissions::integer)));
    IF _proof->>'protocol' IS DISTINCT FROM signer.protocol_at(_tx->>'chain_id',(_tx->>'prepared_height')::numeric)
        OR (_proof->>'protocol'='v0.24.0' AND abs((_proof->>'source_height')::numeric-(_tx->>'prepared_height')::numeric)>5) THEN
        RAISE EXCEPTION 'registration requires current proof context' USING ERRCODE='22023';
    END IF;
    INSERT INTO signer.tx_registration_proof(tx_id,signing_player_id,player_id,address,pubkey,signature,permissions,
        chain_id,protocol,proof_nonce,source_height)
    VALUES((_tx->>'id')::integer,_signing_player_id,_player_id,_address,_proof->>'pubkey',_proof->>'signature',_permissions::integer,
        _proof->>'chain_id',_proof->>'protocol',(_proof->>'proof_nonce')::numeric,(_proof->>'source_height')::bigint);
    RETURN _tx;
END
$function$;

COMMIT;
