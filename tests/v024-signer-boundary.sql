-- Disposable PostgreSQL. Exercise the signup trigger and the TSA login.
\set ON_ERROR_STOP on
BEGIN;
\set keep_signer_history 1
\ir fixtures/v022-signer.sql
\unset keep_signer_history
INSERT INTO structs.api_refresh_state(model,source_height,source_time,inventory_authority)
SELECT m,4795999,to_timestamp(1728000000),'ledger'
FROM unnest(ARRAY['guild_bank','leaderboard_player','leaderboard_guild','leaderboard_reactor',
                  'leaderboard_provider','leaderboard_substation','work']) m;

CREATE FUNCTION pg_temp.move_to(h bigint) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    UPDATE structs.current_block SET height=h,tip_height=h;
    UPDATE sync_state.sync_cursor SET last_height=h,tip_height=h,last_block_time=to_timestamp(1728000000);
    UPDATE sync_state.economy_contract SET last_height=h;
    UPDATE structs.api_refresh_state SET source_height=h,source_time=to_timestamp(1728000000);
    IF h>=4796000 THEN
        INSERT INTO structs.struct_type(id,type,build_difficulty) VALUES (1,'Command Ship',160)
        ON CONFLICT (id) DO UPDATE SET type=EXCLUDED.type,build_difficulty=EXCLUDED.build_difficulty;
        INSERT INTO sync_state.v024_event VALUES ('structstestnet-111',4796000,repeat('A',64),
            to_timestamp(1728000000),0,-1,-1,0,'structs.structs.EventProductionDay','{}');
        INSERT INTO sync_state.v024_contract VALUES ('structstestnet-111',4796000,repeat('A',64),h,repeat('A',64));
        INSERT INTO structs.production_clock VALUES (true,'structstestnet-111',h,to_timestamp(1728000000),20000,1,86400,3,6,1,0);
    END IF;
END $$;
CREATE FUNCTION pg_temp.signup(letter text) RETURNS integer LANGUAGE plpgsql AS $$
DECLARE result integer;
BEGIN
    INSERT INTO structs.player_pending(primary_address,guild_id,pubkey,signature,username,pfp_client_render_attributes)
    VALUES('structs1'||repeat(letter,38),'0-990940','02'||repeat('ab',32),repeat('cd',64),'New Player','{}');
    SELECT id INTO STRICT result FROM signer.tx WHERE command='guild-membership-join-proxy' AND status='pending'
        AND args->>0='structs1'||repeat(letter,38) AND flags ? 'player-pfp-client-render-attributes';
    RETURN result;
END $$;
SELECT pg_temp.move_to(4795999);
INSERT INTO structs.substation(id,owner,deletion_pending) VALUES('4-990940','0-990940',FALSE);
UPDATE structs.guild SET entry_substation_id='4-990940' WHERE id='0-990940';
CREATE TEMP TABLE pending AS SELECT pg_temp.signup('p') AS id,gen_random_uuid() AS inventory;
GRANT SELECT ON pending TO structs_tsa;
SET LOCAL ROLE structs_tsa;
DO $$
DECLARE p record;
BEGIN
    SELECT * INTO p FROM pending;
    PERFORM signer.sync_local_keys_v022(p.inventory,'[{"name":"owner","address":"queuekeyb"}]');
    IF signer.reconcile_local_key_v022(p.inventory,'queuekeyb','structstestnet-111',4795999,4795999,
          '1-990941',33554431,FALSE) IS DISTINCT FROM 'ready'
        OR signer.v024_signing_context(p.id,990941)->>'request_state' IS DISTINCT FROM 'ready'
        OR signer.v024_signing_context(p.id,990941)->>'protocol' IS DISTINCT FROM 'v0.22.0' THEN
        RAISE EXCEPTION 'legacy signup failed';
    END IF;
END $$;
RESET ROLE;
-- Compare recovery outcomes for exactly the same signup.
SAVEPOINT queued;
-- A still unsigned pre-migration claim carries no inventory identity. A
-- recovered worker must release it and re-claim with fresh local evidence.
SELECT signer.claim_transaction_v022();
SELECT pg_temp.move_to(4796000);
SET LOCAL ROLE structs_tsa;
DO $$
DECLARE p record; old_token uuid;
BEGIN
    SELECT * INTO STRICT p FROM pending;
    SELECT claim_token INTO STRICT old_token FROM signer.tx WHERE id=p.id AND claim_inventory_id IS NULL;
    IF signer.v024_signing_context(p.id,990941)->>'request_state' IS DISTINCT FROM 'waiting' THEN
        RAISE EXCEPTION 'unbound claim was signable after activation';
    END IF;
    IF signer.v024_release_unsigned(p.id,old_token) IS NOT TRUE THEN
        RAISE EXCEPTION 'could not return unbound claim to pending';
    END IF;
    PERFORM signer.reconcile_local_key_v022(p.inventory,'queuekeyb','structstestnet-111',4796000,4796000,
        '1-990941',33554431,FALSE);
    IF signer.claim_transaction_v022(p.inventory,false)#>>'{transaction,id}' IS DISTINCT FROM p.id::text THEN
        RAISE EXCEPTION 'did not recover original proxy request with a bound claim';
    END IF;
END $$;
RESET ROLE;
ROLLBACK TO queued;
CREATE TEMP TABLE saved AS
    WITH claim AS (SELECT signer.claim_transaction_v022(inventory)->'transaction' AS t FROM pending)
    SELECT (t->>'id')::int AS id,(t->>'claim_token')::uuid AS token FROM claim;
SAVEPOINT unsigned;
SELECT pg_temp.move_to(4796000);
GRANT SELECT ON saved TO structs_tsa;
SET LOCAL ROLE structs_tsa;
DO $$
DECLARE s record; inv uuid; other uuid:=gen_random_uuid();
BEGIN
    SELECT * INTO STRICT s FROM saved;
    SELECT inventory INTO STRICT inv FROM pending;
    PERFORM signer.sync_local_keys_v022(other,'[{"name":"other","address":"queuekeyb"}]');
    PERFORM signer.reconcile_local_key_v022(other,'queuekeyb','structstestnet-111',4796000,4796000,
        '1-990941',33554431,FALSE);
    IF signer.v024_signing_context(s.id,990941)->>'request_state' IS DISTINCT FROM 'waiting' THEN
        RAISE EXCEPTION 'recovered unsigned join used stale or foreign inventory';
    END IF;
    BEGIN
        PERFORM signer.save_signed_transaction_v022(s.id,s.token,'current'::bytea,0,0,4796000,4796100);
        RAISE EXCEPTION 'saved with stale inventory';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    PERFORM signer.reconcile_local_key_v022(inv,'queuekeyb','structstestnet-111',4796000,4796000,
        '1-990941',33554431,FALSE);
    IF signer.v024_signing_context(s.id,990941)->>'request_state' IS DISTINCT FROM 'ready' THEN
        RAISE EXCEPTION 'reconciled proxy failed to resume';
    END IF;
    PERFORM signer.save_signed_transaction_v022(s.id,s.token,'current'::bytea,0,0,4796000,4796100);
    PERFORM signer.invalidate_local_key_v022(inv,'queuekeyb');
    BEGIN
        PERFORM signer.begin_submission_v022(s.id,s.token);
        RAISE EXCEPTION 'began submission after invalidating its inventory';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    PERFORM signer.reconcile_local_key_v022(inv,'queuekeyb','structstestnet-111',4796000,4796000,
        '1-990941',33554431,FALSE);
    IF signer.begin_submission_v022(s.id,s.token) IS NOT TRUE THEN
        RAISE EXCEPTION 'did not resume prepared transaction';
    END IF;
END $$;
RESET ROLE;
ROLLBACK TO unsigned;
SELECT signer.save_signed_transaction_v022(id,token,'legacy'::bytea,0,0,4795999,4796099) FROM saved;
SAVEPOINT signed;
SELECT pg_temp.move_to(4796000);
DO $$
DECLARE s record;
BEGIN
    SELECT * INTO s FROM saved;
    IF signer.v024_signing_context(s.id,990941)->>'request_state' IS DISTINCT FROM 'expired' THEN
        RAISE EXCEPTION 'stale bytes not expired';
    END IF;
    BEGIN
        PERFORM signer.begin_submission_v022(s.id,s.token);
        RAISE EXCEPTION 'sent legacy bytes after activation';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END $$;

ROLLBACK TO signed;
SELECT signer.begin_submission_v022(id,token) FROM saved;
SELECT pg_temp.move_to(4796000);
DO $$
DECLARE s record; result jsonb;
BEGIN
    SELECT * INTO s FROM saved;
    result:=signer.mark_submission_unknown_v022(s.id,s.token,'simulated timeout');
    IF signer.begin_submission_v022(s.id,s.token) THEN RAISE EXCEPTION 'allowed a second broadcast'; END IF;
    result:=signer.record_submission_result_v022(s.id,s.token,jsonb_build_object(
       'stage','deliver_tx','hash',result->>'tx_hash','code','0','codespace','','log','',
       'height','4796000','index','0','block_hash',repeat('A',64)));
    IF result->>'state' IS DISTINCT FROM 'committed' THEN RAISE EXCEPTION 'lost legacy submission'; END IF;
END $$;

ROLLBACK TO queued;
UPDATE structs.current_block SET tip_height=4796000;
UPDATE sync_state.sync_cursor SET tip_height=4796000;
DO $$
BEGIN
    IF signer.v024_signing_context((SELECT id FROM pending),990941)->>'request_state' IS DISTINCT FROM 'waiting'
        OR signer.claim_transaction_v022((SELECT inventory FROM pending)) IS NOT NULL THEN
        RAISE EXCEPTION 'issued a permit with a cross-upgrade tip';
    END IF;
END $$;
SELECT pg_temp.move_to(4796000);
SET LOCAL ROLE structs_tsa;
DO $$
DECLARE p record;
BEGIN
    SELECT * INTO p FROM pending;
    IF signer.claim_transaction_v022(p.inventory) IS NOT NULL THEN RAISE EXCEPTION 'used legacy inventory at H'; END IF;
    IF signer.reconcile_local_key_v022(p.inventory,'queuekeyb','structstestnet-111',4795999,4796000,
        '1-990941',33554431,FALSE) IS DISTINCT FROM 'waiting-index' THEN RAISE EXCEPTION 'accepted mixed observation'; END IF;
    IF signer.reconcile_local_key_v022(p.inventory,'queuekeyb','structstestnet-111',4796000,4796000,
        '1-990941',33554431,FALSE) IS DISTINCT FROM 'ready' THEN RAISE EXCEPTION 'fresh inventory rejected'; END IF;
END $$;
RESET ROLE;
UPDATE structs.substation SET deletion_pending=TRUE WHERE id='4-990940';
DO $$
BEGIN
    IF signer.claim_transaction_v022((SELECT inventory FROM pending)) IS NOT NULL THEN
        RAISE EXCEPTION 'ignored changed guild entry station';
    END IF;
END $$;
UPDATE structs.substation SET deletion_pending=FALSE WHERE id='4-990940';

-- Only queuekeyb is in this inventory. Rows for the other player must
-- neither hide the next signup nor indefinitely starve ordinary work.
SAVEPOINT paging;
DELETE FROM signer.tx WHERE requested_player_id IN ('1-990940','1-990941');
DO $$
BEGIN
    FOR i IN 1..8 LOOP
        PERFORM signer.tx_player_update_name('1-990940','Other inventory');
    END LOOP;
    PERFORM signer.tx_player_update_name('1-990941','First eligible');
    PERFORM pg_temp.signup(letter) FROM unnest(ARRAY['q','r','s','t']) letter;
END $$;
SET LOCAL ROLE structs_tsa;
DO $$
DECLARE inv uuid:=(SELECT inventory FROM pending); t jsonb;
BEGIN
    FOR i IN 1..4 LOOP
        t:=signer.claim_transaction_v022(inv,false)->'transaction';
        IF t->>'command' IS DISTINCT FROM
            (CASE WHEN i=4 THEN 'player-update-name' ELSE 'guild-membership-join-proxy' END) THEN
            RAISE EXCEPTION 'lost signup or starved ordinary work at claim %',i;
        END IF;
        PERFORM signer.abort_unsent_transaction_v022((t->>'id')::integer,(t->>'claim_token')::uuid,'fixture');
    END LOOP;
END $$;
ROLLBACK TO paging;

-- Each complete page of blocked work costs one poll. After the first
-- successful claim, the next four must not rescan those pages.
CREATE FUNCTION pg_temp.check_rotation(blocked integer,empty_pages integer)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE inv uuid:=(SELECT inventory FROM pending); t jsonb; previous_id integer:=0;
BEGIN
    DELETE FROM signer.tx WHERE requested_player_id IN ('1-990940','1-990941');
    FOR i IN 1..blocked LOOP
        PERFORM signer.tx_player_update_name('1-990940','Other inventory');
    END LOOP;
    FOR i IN 1..5 LOOP
        PERFORM signer.tx_player_update_name('1-990941','Next page');
    END LOOP;
    -- Give the pending rows a tied timestamp older than the claim updates.
    UPDATE signer.tx SET updated_at=now()-interval '1 minute'
        WHERE requested_player_id IN ('1-990940','1-990941');
    SET LOCAL ROLE structs_tsa;
    FOR i IN 1..empty_pages LOOP
        IF signer.claim_transaction_v022(inv,false) IS NOT NULL THEN
            RAISE EXCEPTION 'claimed past a bounded page at poll % with % blocked',i,blocked;
        END IF;
    END LOOP;
    FOR i IN 1..5 LOOP
        t:=signer.claim_transaction_v022(inv,false)->'transaction';
        IF t->>'requested_player_id' IS DISTINCT FROM '1-990941' OR (t->>'id')::integer<=previous_id THEN
            RAISE EXCEPTION 'lost queue position on claim % with % blocked',i,blocked;
        END IF;
        previous_id:=(t->>'id')::integer;
        PERFORM signer.abort_unsent_transaction_v022(previous_id,(t->>'claim_token')::uuid,'fixture');
    END LOOP;
    -- Reaching the end must still wrap to earlier work once it becomes eligible.
    IF signer.claim_transaction_v022(inv,false) IS NOT NULL THEN
        RAISE EXCEPTION 'claimed work from another inventory';
    END IF;
    PERFORM signer.sync_local_keys_v022(inv,'[{"name":"other","address":"queuekeya"}]');
    PERFORM signer.reconcile_local_key_v022(inv,'queuekeya','structstestnet-111',4796000,4796000,
        '1-990940',33554431,FALSE);
    IF signer.claim_transaction_v022(inv,false)#>>'{transaction,requested_player_id}' IS DISTINCT FROM '1-990940' THEN
        RAISE EXCEPTION 'failed to revisit earlier requests after queue wrap';
    END IF;
    RESET ROLE;
END $$;
SAVEPOINT rotation;
SELECT pg_temp.check_rotation(30,1);
ROLLBACK TO rotation;
SELECT pg_temp.check_rotation(120,5);
ROLLBACK TO rotation;
SELECT pg_temp.check_rotation(240,10);
ROLLBACK TO rotation;

SET LOCAL ROLE structs_tsa;
DO $$
DECLARE p record; claim jsonb; token uuid; context jsonb;
BEGIN
    SELECT * INTO p FROM pending;
    claim:=signer.claim_transaction_v022(p.inventory);
    token:=(claim->'transaction'->>'claim_token')::uuid;
    context:=signer.v024_signing_context(p.id,990941);
    IF (claim->'transaction'->>'id')::int IS DISTINCT FROM p.id OR claim->'account'->>'address' IS DISTINCT FROM 'queuekeyb'
        OR context->>'request_state' IS DISTINCT FROM 'ready' OR context->>'protocol' IS DISTINCT FROM 'v0.24.0' THEN
        RAISE EXCEPTION 'queued proxy failed at H';
    END IF;
    PERFORM signer.save_signed_transaction_v022(p.id,token,'current'::bytea,0,0,4796000,4796100);
    IF signer.begin_submission_v022(p.id,token) IS DISTINCT FROM TRUE THEN RAISE EXCEPTION 'no send permit at H'; END IF;
END $$;
RESET ROLE;
SELECT pg_temp.signup('q');
ROLLBACK;
