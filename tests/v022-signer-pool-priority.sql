-- Disposable PostgreSQL only. SQL proofs are encoding fixtures, not signatures.
\set ON_ERROR_STOP on
BEGIN;
\ir fixtures/v022-signer.sql
CREATE FUNCTION pg_temp.claim_priority_test() RETURNS JSONB LANGUAGE sql AS $$
    SELECT signer.CLAIM_TRANSACTION_V022('30000000-0000-0000-0000-000000000001'::uuid);
$$;
CREATE FUNCTION pg_temp.test_pool_priority() RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE
    inventory UUID := '30000000-0000-0000-0000-000000000001';
    address TEXT := 'structs1' || repeat('p',38);
    pubkey TEXT := '0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798';
    signature TEXT := repeat('ab',64);
    request JSONB; claim JSONB; pool_request JSONB; registration JSONB; context JSONB;
    oldest INTEGER; pending_id INTEGER; account_id INTEGER; registration_id INTEGER;
BEGIN
    INSERT INTO structs.substation(id,owner,deletion_pending) VALUES('4-990940','0-990940',FALSE);
    UPDATE structs.guild SET entry_substation_id='4-990940' WHERE id='0-990940';
    PERFORM signer.SYNC_LOCAL_KEYS_V022(inventory,'[{"name":"owner","address":"queuekeyb"}]');
    PERFORM signer.RECONCILE_LOCAL_KEY_V022(inventory,'queuekeyb','structstestnet-111',3353000,3353000,'1-990941',33554431,FALSE);
    FOR n IN 1..722 LOOP
        request := signer.CREATE_PROXY_TRANSACTION_V022('1-990941','0-990940',
            'structs1' || lpad(translate(to_hex(n),'0123456789abcdef','qpzry9x8gf2tvdws'),38,'q'),
            pubkey,signature,'{}');
    END LOOP;
    claim := pg_temp.claim_priority_test();
    IF claim IS NULL THEN RAISE EXCEPTION 'backlog did not claim'; END IF;
    SELECT min(id) INTO oldest FROM signer.tx WHERE status='pending';
    pending_id := oldest;
    SELECT jsonb_build_object('chain_id',chain_id,'player_id',requested_player_id,
        'address','queuekeyb','created_at',extract(epoch FROM created_at)::text)
        INTO context FROM signer.tx WHERE id=pending_id;
    pool_request := signer.REQUEST_POOL_ACCOUNT_V022(inventory,990941,990941,pending_id,
        33554431,40,gen_random_uuid(),context);
    IF pool_request IS NULL THEN RAISE EXCEPTION 'busy role did not request a pool key'; END IF;
    account_id := (pool_request->>'id')::integer;
    PERFORM signer.CLAIM_ACCOUNT_V022();
    context := jsonb_build_object('chain_id','structstestnet-111','protocol','v0.22.0',
        'source_height','3353000','player_id','1-990941','address',address,
        'proof_nonce','0','registered_player_id','','timeout_height','0');
    registration := signer.UPDATE_PENDING_ACCOUNT(account_id,'1-990941',address,pubkey,signature,33554431,context);
    SELECT registration_tx_id INTO registration_id FROM signer.account WHERE id=account_id;
    IF registration_id IS NULL THEN RAISE EXCEPTION 'registration was not queued'; END IF;
    -- Priority cannot steal an account from an existing claim.
    IF pg_temp.claim_priority_test() IS NOT NULL THEN
        RAISE EXCEPTION 'registration stole a busy signer'; END IF;
    PERFORM signer.ABORT_UNSENT_TRANSACTION_V022((claim->'transaction'->>'id')::integer,
        (claim->'transaction'->>'claim_token')::uuid,'fixture release');
    UPDATE signer.local_key SET observed_at=NOW()-INTERVAL '121 seconds' WHERE inventory_id=inventory;
    IF pg_temp.claim_priority_test() IS NOT NULL THEN
        RAISE EXCEPTION 'priority bypassed stale inventory'; END IF;
    UPDATE signer.local_key SET observed_at=NOW() WHERE inventory_id=inventory;
    -- A high-priority registration without authority must not block eligible joins.
    UPDATE structs.permission SET val=512 WHERE id='8-queuekeyb@0';
    claim := pg_temp.claim_priority_test();
    IF (claim->'transaction'->>'id')::integer IS DISTINCT FROM oldest THEN
        RAISE EXCEPTION 'ineligible registration blocked ordinary FIFO work'; END IF;
    PERFORM signer.ABORT_UNSENT_TRANSACTION_V022(oldest,(claim->'transaction'->>'claim_token')::uuid,'fixture release');
    UPDATE structs.permission SET val=33554431 WHERE id='8-queuekeyb@0';
    -- The newly queued registration must win despite hundreds of older joins.
    claim := pg_temp.claim_priority_test();
    IF (claim->'transaction'->>'id')::integer IS DISTINCT FROM registration_id THEN
        RAISE EXCEPTION 'pool registration waited behind join backlog'; END IF;
    PERFORM signer.ABORT_UNSENT_TRANSACTION_V022(registration_id,
        (claim->'transaction'->>'claim_token')::uuid,'fixture renewal');
    registration := signer.RENEW_ACCOUNT_REGISTRATION_V022(account_id,registration_id,signature,context);
    SELECT registration_tx_id INTO registration_id FROM signer.account WHERE id=account_id;
    claim := pg_temp.claim_priority_test();
    IF (claim->'transaction'->>'id')::integer IS DISTINCT FROM registration_id THEN
        RAISE EXCEPTION 'renewed pool registration lost priority'; END IF;
    PERFORM signer.ABORT_UNSENT_TRANSACTION_V022(registration_id,
        (claim->'transaction'->>'claim_token')::uuid,'fixture complete');
    -- An ordinary address registration cannot gain priority just by command name.
    PERFORM signer.tx_address_register('1-990941','structs1' || repeat('r',38),pubkey,signature,33554431,
        context || jsonb_build_object('address','structs1' || repeat('r',38)));
    SELECT min(id) INTO oldest FROM signer.tx WHERE status='pending';
    claim := pg_temp.claim_priority_test();
    IF (claim->'transaction'->>'id')::integer IS DISTINCT FROM oldest THEN
        RAISE EXCEPTION 'ordinary FIFO changed or unmanaged registration gained priority'; END IF;
END $$;
SELECT pg_temp.test_pool_priority();
ROLLBACK;
