-- SQL-only managed registration transition in a disposable migrated database.
\set ON_ERROR_STOP on
BEGIN;
\ir fixtures/v022-signer.sql
DELETE FROM structs.production_clock;
DELETE FROM sync_state.v024_contract;
UPDATE sync_state.sync_cursor SET last_height=4795999,tip_height=4795999;
UPDATE sync_state.economy_contract SET last_height=4795999;
UPDATE structs.current_block SET height=4795999,tip_height=4795999;
UPDATE structs.api_refresh_state SET source_height=4795999;

CREATE FUNCTION pg_temp.proof_context(addr text, h integer) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object('chain_id','structstestnet-111','protocol',signer.protocol_at('structstestnet-111',h),
        'source_height',h::text,'player_id','1-990940','address',addr,'proof_nonce','9',
        'registered_player_id','','timeout_height','0')
$$;

-- Leave one send awaiting confirmation, one prepared, and one never claimed.
DO $$
DECLARE addr text; request_id int; token uuid; claim jsonb;
BEGIN
    FOR i IN 1..3 LOOP
        addr:='structs1'||repeat(substr('qrs',i,1),38);
        INSERT INTO signer.account(id,role_id,status) VALUES(990950+i,990940,'generating');
        request_id:=(signer.update_pending_account(990950+i,'1-990940',addr,'02'||repeat('ab',32),
            repeat('cd',64),16,pg_temp.proof_context(addr,4795999))->>'id')::int;
        IF i=3 THEN
            UPDATE signer.tx SET status='error' WHERE id=request_id;
            IF signer.registration_failed_v022(request_id) THEN RAISE EXCEPTION 'bare error treated as failed'; END IF;
            UPDATE signer.tx SET status='pending' WHERE id=request_id;
            EXIT;
        END IF;
        claim:=signer.claim_transaction_v022()->'transaction';
        IF (claim->>'id')::int IS DISTINCT FROM request_id THEN RAISE EXCEPTION 'missing pre-upgrade claim'; END IF;
        token:=(claim->>'claim_token')::uuid;
        PERFORM signer.save_signed_transaction_v022(request_id,token,convert_to('registration-'||i,'UTF8'),1,1,4795999,4796100);
        IF i=1 THEN
            PERFORM signer.begin_submission_v022(request_id,token);
            PERFORM signer.mark_submission_unknown_v022(request_id,token,'transport interrupted');
        END IF;
    END LOOP;
END $$;

UPDATE sync_state.sync_cursor SET last_height=4796000,tip_height=4796000;
UPDATE sync_state.economy_contract SET last_height=4796000;
UPDATE structs.current_block SET height=4796000,tip_height=4796000;
UPDATE structs.api_refresh_state SET source_height=4796000;
INSERT INTO structs.api_refresh_state(model,source_height,source_time,refreshed_at,inventory_authority)
SELECT m,4796000,'2026-10-30T00:00:00Z',now(),'ledger'
FROM unnest(ARRAY['guild_bank','leaderboard_player','leaderboard_guild','leaderboard_reactor',
                  'leaderboard_provider','leaderboard_substation','work']) m;
INSERT INTO sync_state.v024_contract VALUES ('structstestnet-111',4796000,repeat('A',64),4796000,repeat('A',64));
\ir fixtures/v024-activation.sql
INSERT INTO structs.production_clock VALUES(true,'structstestnet-111',4796000,'2026-10-30T00:00:00Z',20756,1,86400,3,6,1,0);
INSERT INTO structs.player_address(address,player_id,status) VALUES('structs1'||repeat('q',38),'1-990940','approved');
INSERT INTO structs.permission(id,val) VALUES('8-structs1'||repeat('q',38)||'@0',16);

SET LOCAL ROLE structs_tsa;
DO $$
DECLARE t signer.tx%ROWTYPE; replacement jsonb; addr text; ctx jsonb;
BEGIN
    -- Run the same retirement pass the worker uses, even with no free signer.
    PERFORM signer.v024_retire_pending();
    FOR i IN 1..3 LOOP
        SELECT tx.* INTO STRICT t FROM signer.account a JOIN signer.tx tx ON tx.id=a.registration_tx_id
            WHERE a.id=990950+i;
        addr:=t.args->>1;
        IF i=1 THEN
            IF signer.registration_failed_v022(t.id) OR signer.account_registration_ready_v022(990951,t.id) THEN
                RAISE EXCEPTION 'unknown send was resolved by height alone';
            END IF;
            PERFORM signer.record_submission_result_v022(t.id,t.claim_token,jsonb_build_object('stage','deliver_tx',
                'hash',signer.submission_v022(t.id)->>'tx_hash','code','0','codespace','','log','',
                'height','4795999','index','0','block_hash',repeat('A',64)));
            IF signer.registration_failed_v022(t.id)
                OR NOT signer.account_registration_ready_v022(990951,t.id)
                OR signer.activate_account_v022(990951,t.id)->>'status' IS DISTINCT FROM 'available' THEN
                RAISE EXCEPTION 'confirmed pre-upgrade registration did not activate';
            END IF;
            CONTINUE;
        END IF;
        IF i=2 THEN
            IF signer.registration_failed_v022(t.id)
               OR signer.v024_signing_context(t.id,t.account_id)->>'request_state' IS DISTINCT FROM 'expired' THEN
                RAISE EXCEPTION 'prepared registration was reusable or already replaced';
            END IF;
            PERFORM signer.abort_unsent_transaction_v022(t.id,t.claim_token,'registration requires new context');
        END IF;
        IF NOT signer.registration_failed_v022(t.id) THEN RAISE EXCEPTION 'missing definitive failure for %',i; END IF;
        BEGIN
            PERFORM signer.renew_account_registration_v022(990950+i,t.id,repeat('ef',64),
                pg_temp.proof_context(addr,4795999));
            RAISE EXCEPTION 'renewal reused old protocol';
        EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
        ctx:=pg_temp.proof_context(addr,4796000);
        replacement:=signer.renew_account_registration_v022(990950+i,t.id,repeat('ef',64),ctx);
        IF (replacement->>'id')::int=t.id OR replacement->>'prepared_height' IS DISTINCT FROM '4796000'
           OR signer.renew_account_registration_v022(990950+i,t.id,repeat('ef',64),ctx) IS DISTINCT FROM replacement THEN
            RAISE EXCEPTION 'replacement was not fresh and idempotent';
        END IF;
    END LOOP;
END $$;
RESET ROLE;
DO $$
BEGIN
    IF (SELECT count(*) FROM signer.account_registration h
        JOIN signer.tx_registration_proof p ON p.tx_id=h.tx_id
        JOIN signer.tx_registration_proof old ON old.tx_id=h.previous_tx_id
        WHERE h.account_id IN (990952,990953) AND p.protocol='v0.24.0' AND old.protocol='v0.22.0'
          AND (p.address,p.pubkey,p.permissions)=(old.address,old.pubkey,old.permissions))<>2 THEN
        RAISE EXCEPTION 'missing registration history across the upgrade';
    END IF;
END $$;
ROLLBACK;
