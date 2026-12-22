-- Revert structs-pg:v024-signer-era from pg
BEGIN;
SET LOCAL lock_timeout='5s';
DO $$
BEGIN
    IF signer.v024_active() OR EXISTS (SELECT FROM signer.tx_registration_proof WHERE protocol='v0.24.0') THEN
        RAISE EXCEPTION 'cannot remove v024 registration evidence';
    END IF;
END $$;

-- Replace in place so existing dependencies, ownership and grants survive.
-- Require each overload before CREATE OR REPLACE can assign default grants.
DO $check$
BEGIN
    PERFORM 'signer.registration_context(character varying,character varying,character varying,character varying,numeric,jsonb)'::regprocedure;
END $check$;

CREATE OR REPLACE FUNCTION signer.registration_context(_player_id character varying, _address character varying, _pubkey character varying, _signature character varying, _permissions numeric, _context jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
DECLARE _permission TEXT; _nonce TEXT; _height TEXT;
BEGIN
    _permission := signer.PERMISSION_ARGUMENT(_permissions);
    IF _player_id IS NULL OR _player_id !~ '^1-[1-9][0-9]*$'
        OR _address IS NULL OR _address !~ '^structs1[ac-hj-np-z02-9]{38}$'
        OR _pubkey IS NULL OR _pubkey !~* '^(02|03)[0-9a-f]{64}$'
        OR _signature IS NULL OR _signature !~* '^[0-9a-f]{128}([0-9a-f]{2})?$' THEN
        RAISE EXCEPTION 'invalid registration identity or proof encoding' USING ERRCODE='22023';
    END IF;
    PERFORM signer.UINT64_ARGUMENT(substring(_player_id from 3)::numeric,'registration player',FALSE);
    IF _context IS NULL OR jsonb_typeof(_context)<>'object' THEN
        RAISE EXCEPTION 'registration requires explicit proof context' USING ERRCODE='22023';
    END IF;
    IF NOT _context ?& ARRAY['chain_id','protocol','source_height','player_id','address',
            'proof_nonce','registered_player_id','timeout_height']
        OR (_context - ARRAY['chain_id','protocol','source_height','player_id','address',
            'proof_nonce','registered_player_id','timeout_height'])<>'{}'::jsonb
        OR EXISTS (SELECT 1 FROM jsonb_each(_context) c WHERE jsonb_typeof(c.value)<>'string')
        OR _context->>'chain_id'<>'structstestnet-111' OR _context->>'protocol'<>'v0.22.0'
        OR _context->>'player_id'<>_player_id OR _context->>'address'<>_address
        OR _context->>'registered_player_id'<>'' OR _context->>'timeout_height'<>'0' THEN
        RAISE EXCEPTION 'registration proof context does not match this request' USING ERRCODE='22023';
    END IF;
    _nonce := _context->>'proof_nonce'; _height := _context->>'source_height';
    IF _nonce !~ '^(0|[1-9][0-9]{0,19})$' OR _height !~ '^[1-9][0-9]{0,15}$' THEN
        RAISE EXCEPTION 'registration nonce and height must be exact integer strings' USING ERRCODE='22023';
    END IF;
    PERFORM signer.UINT64_ARGUMENT(_nonce::numeric,'registration nonce');
    IF _height::numeric NOT BETWEEN 3353000 AND 9007199254740991 THEN
        RAISE EXCEPTION 'registration proof is outside the v0.22 height range' USING ERRCODE='22023';
    END IF;
    RETURN _context || jsonb_build_object('pubkey',lower(_pubkey),'signature',lower(_signature),
        'permissions',_permission,'message','CHAIN' || (_context->>'chain_id') || '|REGISTERADDRESSPLAYER'
            || _player_id || 'ADDRESS' || _address || 'NONCE' || _nonce);
END
$function$;

ALTER TABLE signer.tx_registration_proof DROP CONSTRAINT tx_registration_proof_protocol_check,
    ADD CONSTRAINT tx_registration_proof_protocol_check CHECK (protocol='v0.22.0');
DROP FUNCTION signer.v024_active(),signer.v024_proof_shape(text,text),signer.protocol_at(text,numeric);
-- PostgreSQL retains the unused enum labels. No wrapper can enqueue them.
COMMIT;
