-- Disposable PostgreSQL only; opaque bytes exercise persistence, not signatures.
\set ON_ERROR_STOP on
BEGIN;
\ir fixtures/v022-signer.sql
CREATE FUNCTION pg_temp.advance_index(_height BIGINT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    UPDATE sync_state.sync_cursor SET last_height=_height,tip_height=_height;
    UPDATE structs.current_block SET height=_height,tip_height=_height;
    UPDATE sync_state.economy_contract SET last_height=_height;
    UPDATE structs.api_refresh_state SET source_height=_height;
    IF NOT (SELECT transaction_ready FROM structs.api_readiness(ARRAY[]::text[])) THEN
        RAISE EXCEPTION 'fixture index advance is not ready'; END IF;
END $$;
CREATE FUNCTION pg_temp.save_after_index_advance(delta INTEGER) RETURNS VOID LANGUAGE plpgsql AS $$
DECLARE claim JSONB; tx_id INTEGER; token UUID; saved JSONB; rejected BOOLEAN := FALSE;
BEGIN
    PERFORM signer.tx_player_update_name('1-990940','observation window');
    claim := signer.CLAIM_TRANSACTION_V022();
    tx_id := (claim->'transaction'->>'id')::integer;
    token := (claim->'transaction'->>'claim_token')::uuid;
    IF tx_id IS NULL THEN RAISE EXCEPTION 'fixture claim missing'; END IF;
    PERFORM pg_temp.advance_index(3353000+delta);
    BEGIN
        saved := signer.SAVE_SIGNED_TRANSACTION_V022(tx_id,token,'opaque'::bytea,0,0,3353000,3353100);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected := TRUE;
    END;
    IF rejected IS DISTINCT FROM (delta>5) THEN
        RAISE EXCEPTION 'wrong save outcome for index advance %: rejected %',delta,rejected; END IF;
    IF NOT rejected AND (saved->>'source_height'<>'3353000' OR saved->>'state'<>'prepared') THEN
        RAISE EXCEPTION 'save changed observation identity'; END IF;
END $$;
SAVEPOINT cases;
SELECT pg_temp.save_after_index_advance(0);
ROLLBACK TO cases;
SELECT pg_temp.save_after_index_advance(1);
ROLLBACK TO cases;
SELECT pg_temp.save_after_index_advance(5);
ROLLBACK TO cases;
SELECT pg_temp.save_after_index_advance(6);
ROLLBACK TO cases;
DO $$
DECLARE inventory UUID := '40000000-0000-0000-0000-000000000001'; state TEXT;
    claim JSONB; rejected BOOLEAN := FALSE;
BEGIN
    PERFORM signer.SYNC_LOCAL_KEYS_V022(inventory,'[{"name":"key","address":"queuekeya"}]');
    PERFORM pg_temp.advance_index(3353005);
    state := signer.RECONCILE_LOCAL_KEY_V022(inventory,'queuekeya','structstestnet-111',3353000,3353001,'1-990940',33554431,FALSE);
    IF state<>'ready' THEN RAISE EXCEPTION 'bounded index advancement blocked inventory'; END IF;
    UPDATE structs.permission SET val=16 WHERE id='8-queuekeya@0';
    state := signer.RECONCILE_LOCAL_KEY_V022(inventory,'queuekeya','structstestnet-111',3353000,3353001,'1-990940',33554431,FALSE);
    IF state<>'waiting-index' THEN RAISE EXCEPTION 'inventory ignored changed current permissions'; END IF;
    UPDATE structs.permission SET val=33554431 WHERE id='8-queuekeya@0';
    UPDATE structs.player_address SET status='revoked' WHERE address='queuekeya';
    state := signer.RECONCILE_LOCAL_KEY_V022(inventory,'queuekeya','structstestnet-111',3353000,3353001,'1-990940',33554431,FALSE);
    IF state<>'waiting-index' THEN RAISE EXCEPTION 'inventory ignored revoked association'; END IF;
    UPDATE structs.player_address SET status='approved' WHERE address='queuekeya';
    state := signer.RECONCILE_LOCAL_KEY_V022(inventory,'queuekeya','structstestnet-111',3353000,3353001,'1-990940',33554431,TRUE);
    IF state<>'held' THEN RAISE EXCEPTION 'inventory ignored unresolved journal'; END IF;
    PERFORM pg_temp.advance_index(3353006);
    state := signer.RECONCILE_LOCAL_KEY_V022(inventory,'queuekeya','structstestnet-111',3353000,3353001,'1-990940',33554431,FALSE);
    IF state<>'waiting-index' THEN RAISE EXCEPTION 'inventory accepted stale observation'; END IF;
END $$;
ROLLBACK TO cases;
DO $$
DECLARE claim JSONB; rejected BOOLEAN := FALSE;
BEGIN
    PERFORM signer.tx_player_update_name('1-990940','authority still required');
    claim := signer.CLAIM_TRANSACTION_V022();
    PERFORM pg_temp.advance_index(3353001);
    UPDATE structs.permission SET val=16 WHERE id='8-queuekeya@0';
    BEGIN
        PERFORM signer.SAVE_SIGNED_TRANSACTION_V022((claim->'transaction'->>'id')::integer,
            (claim->'transaction'->>'claim_token')::uuid,'opaque'::bytea,0,0,3353000,3353100);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected := TRUE;
    END;
    IF NOT rejected THEN RAISE EXCEPTION 'save accepted revoked authority within slack window'; END IF;
END $$;
ROLLBACK;
