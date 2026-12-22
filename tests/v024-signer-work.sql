-- Disposable PostgreSQL only. Use a fixed v1 production vector with work=1,
-- nonce=0 and no signing key or external submission.
\set ON_ERROR_STOP on
BEGIN;
\ir fixtures/v022-signer.sql

CREATE FUNCTION pg_temp.work_height(h bigint) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    UPDATE sync_state.sync_cursor SET last_height=h,tip_height=h;
    UPDATE structs.current_block SET height=h,tip_height=h;
    UPDATE sync_state.economy_contract SET last_height=h;
    UPDATE structs.api_refresh_state SET source_height=h;
    UPDATE sync_state.v024_contract SET last_height=h;
    UPDATE structs.production_clock SET height=h;
END $$;

CREATE FUNCTION pg_temp.work_context(request_id integer,expected text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE ctx jsonb:=signer.v024_signing_context(request_id,990940);
BEGIN
    IF ctx->>'transaction_ready' IS DISTINCT FROM 'true' OR ctx->>'request_state' IS DISTINCT FROM expected
       OR EXISTS (SELECT FROM signer.authorized_accounts_v022(request_id) WHERE account_id=990940)
          IS DISTINCT FROM (expected='ready') THEN
        RAISE EXCEPTION 'expected % for request %, got %',expected,request_id,ctx;
    END IF;
END $$;

CREATE FUNCTION pg_temp.reject_mine(proof text,nonce text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    PERFORM signer.tx_struct_ore_mine_complete('1-990940','5-990940',proof,nonce);
    RAISE EXCEPTION 'unexpectedly accepted mining proof % nonce %',proof,nonce;
EXCEPTION WHEN invalid_parameter_value THEN NULL;
END $$;

INSERT INTO structs.api_refresh_state(model,source_height,source_time,inventory_authority)
SELECT m,4795999,'2026-10-30T00:00:00Z','ledger'
FROM unnest(ARRAY['guild_bank','leaderboard_player','leaderboard_guild','leaderboard_reactor',
                  'leaderboard_provider','leaderboard_substation','work']) m;
INSERT INTO structs.struct_type(id,category,planetary_mining,passive_draw_p) VALUES (990940,'planet','oreMiningRig',10);
INSERT INTO structs.planet(id,owner,status,map) VALUES ('2-990940','1-990940','active','{"land":["5-990940"]}');
UPDATE structs.player SET planet_id='2-990940' WHERE id='1-990940';
INSERT INTO structs.struct(id,index,type,owner,location_type,location_id,operating_ambit,slot,is_destroyed)
VALUES ('5-990940',990940,990940,'1-990940','planet','2-990940','land',0,false);
INSERT INTO structs.struct_attribute(id,object_id,object_type,attribute_type,val)
VALUES ('1-5-990940','5-990940','struct','status',7);
INSERT INTO structs.grid(id,object_id,object_type,attribute_type,val)
VALUES ('0-2-990940','2-990940','planet','ore',1),('4-1-990940','1-990940','player','structsLoad',25010);

SELECT pg_temp.work_height(4795999);
DO $$
DECLARE request_id integer;
BEGIN
    PERFORM signer.tx_struct_ore_mine_complete('1-990940','5-990940','legacy proof','opaque nonce');
    SELECT id INTO STRICT request_id FROM signer.tx WHERE prepared_height=4795999;
    PERFORM pg_temp.work_context(request_id,'ready');
    IF EXISTS (SELECT FROM signer.v024_work_request) THEN RAISE EXCEPTION 'legacy proof bound to v1 work'; END IF;
END $$;

INSERT INTO sync_state.v024_contract VALUES('structstestnet-111',4796000,repeat('A',64),4796000,repeat('A',64));
\ir fixtures/v024-activation.sql
INSERT INTO structs.production_clock VALUES(true,'structstestnet-111',4796000,'2026-10-30T00:00:00Z',
    20756,1,86400,3,6,1,0);
INSERT INTO structs.production_slot(player_id,kind,struct_id,planet_id,attempt,solved_day,has_solved,progress,
    snapshot_load,source_height,job_day,start_height,start_seconds,start_nanos,draw,step,work,header,challenge,version)
VALUES ('1-990940',1,'5-990940','2-990940',1,0,false,0,25010,4796000,20756,4796000,20756*86400,0,10,1,1,
    decode(repeat('aa',32),'hex'),decode('2ef9ab5f60c7fa184f7eeb18bffc70ec1ef613ed6b8734121fc73e8d2a8ce9d1','hex'),1);
SELECT pg_temp.work_height(4796000);
DO $$
DECLARE request_id integer;
BEGIN
    SELECT id INTO STRICT request_id FROM signer.tx WHERE prepared_height=4795999;
    PERFORM pg_temp.work_context(request_id,'expired');
    IF signer.claim_transaction_v022(gen_random_uuid()) IS NOT NULL THEN RAISE EXCEPTION 'claimed legacy proof'; END IF;
    PERFORM signer.v024_retire_pending();
    IF NOT EXISTS (SELECT FROM signer.tx t JOIN signer.v024_retirement r ON r.tx_id=t.id
                   WHERE t.id=request_id AND t.status='error') THEN
        RAISE EXCEPTION 'legacy proof not retired';
    END IF;
    IF NOT EXISTS (SELECT FROM view.work_v024 WHERE object_id='5-990940' AND category='MINE'
          AND status='waiting' AND submission_blocker='activation_block' AND first_legal_height=4796001) THEN
        RAISE EXCEPTION 'missing activation-block job';
    END IF;
    PERFORM pg_temp.reject_mine('legacy proof','opaque nonce');
    PERFORM pg_temp.reject_mine('11a5c5b5c61770ef82f1428afb3ecb0da563c908802c7e96b51e794627317536','0');
END $$;

SELECT pg_temp.work_height(4796001);
DO $$
DECLARE
    proof constant text:='11a5c5b5c61770ef82f1428afb3ecb0da563c908802c7e96b51e794627317536';
    inventory uuid:=gen_random_uuid();
    request_id integer;
    pending_id integer;
    claim jsonb;
    token uuid;
BEGIN
    IF NOT EXISTS (SELECT FROM view.work_v024 WHERE object_id='5-990940' AND category='MINE'
          AND status='eligible' AND attempt=1 AND step=1 AND height=4796001) THEN
        RAISE EXCEPTION 'expected eligible production job at H+1';
    END IF;
    PERFORM pg_temp.reject_mine(repeat('a',64),'0');
    PERFORM pg_temp.reject_mine(proof,'00');
    PERFORM pg_temp.reject_mine(proof,'1');
    PERFORM signer.tx_struct_ore_mine_complete('1-990940','5-990940',proof,'0');
    SELECT tx_id INTO STRICT request_id FROM signer.v024_work_request
        WHERE owner_id='1-990940' AND category='MINE' AND object_id='5-990940' AND target_id='5-990940'
          AND start_height=4796000 AND attempt=1 AND step=1 AND deadline=20757*86400;
    PERFORM pg_temp.work_context(request_id,'ready');
    PERFORM signer.sync_local_keys_v022(inventory,'[{"name":"owner","address":"queuekeya"}]');
    PERFORM signer.reconcile_local_key_v022(inventory,'queuekeya','structstestnet-111',4796001,4796001,
        '1-990940',33554431,false);
    UPDATE structs.planet SET location_list_start='9-990941' WHERE id='2-990940';
    PERFORM pg_temp.work_context(request_id,'waiting');
    IF signer.claim_transaction_v022(inventory) IS NOT NULL THEN RAISE EXCEPTION 'claimed blocked job'; END IF;
    UPDATE structs.planet SET location_list_start=NULL WHERE id='2-990940';
    claim:=signer.claim_transaction_v022(inventory);
    IF claim#>>'{transaction,id}' IS DISTINCT FROM request_id::text THEN RAISE EXCEPTION 'eligible job not claimed'; END IF;
    token:=(claim#>>'{transaction,claim_token}')::uuid;
    UPDATE structs.grid SET val=0 WHERE id='0-2-990940';
    PERFORM pg_temp.work_context(request_id,'waiting');
    BEGIN
        PERFORM signer.save_signed_transaction_v022(request_id,token,'\x01',1,0,4796001,0);
        RAISE EXCEPTION 'saved while out of ore';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    UPDATE structs.grid SET val=1 WHERE id='0-2-990940';
    PERFORM signer.save_signed_transaction_v022(request_id,token,'\x01',1,0,4796001,0);
    PERFORM pg_temp.work_context(request_id,'ready');

    -- A new valid attempt on the very same rig cannot inherit the saved proof.
    UPDATE structs.production_slot SET attempt=2,
        challenge=decode('75b7cc3a77f56eebcf005f9a52aa5e4edab4810b91da5039dfca739fdd630133','hex')
        WHERE player_id='1-990940' AND kind=1;
    IF NOT EXISTS (SELECT FROM view.work_v024 WHERE object_id='5-990940' AND status='eligible' AND attempt=2)
        THEN RAISE EXCEPTION 'expected eligible replacement job'; END IF;
    PERFORM pg_temp.work_context(request_id,'expired');
    PERFORM pg_temp.reject_mine(proof,'0');
    BEGIN
        PERFORM signer.begin_submission_v022(request_id,token);
        RAISE EXCEPTION 'issued send permit on a stale attempt';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    IF NOT EXISTS (SELECT FROM signer.tx_submission WHERE tx_id=request_id AND state='prepared')
        THEN RAISE EXCEPTION 'stale proof changed submission state'; END IF;

    -- A job can disappear while pending. Claim sweeps should retire only
    -- that request and leave the already prepared submission to its worker.
    PERFORM signer.tx_struct_ore_mine_complete('1-990940','5-990940',
        '0a64fcb0fee2167ac9e7328692a5b67692f24f654bf12e15455eddc47e44af36','0');
    SELECT tx_id INTO STRICT pending_id FROM signer.v024_work_request WHERE attempt=2;
    PERFORM pg_temp.work_context(pending_id,'ready');
    DELETE FROM structs.production_slot WHERE player_id='1-990940' AND kind=1;
    PERFORM pg_temp.work_context(pending_id,'expired');
    IF signer.claim_transaction_v022(inventory) IS NOT NULL THEN RAISE EXCEPTION 'claimed vanished job'; END IF;
    PERFORM signer.v024_retire_pending();
    IF NOT EXISTS (SELECT FROM signer.tx t JOIN signer.v024_retirement r ON r.tx_id=t.id
                   WHERE t.id=pending_id AND t.status='error')
       OR EXISTS (SELECT FROM signer.v024_retirement WHERE tx_id=request_id)
       OR NOT EXISTS (SELECT FROM signer.tx WHERE id=request_id AND status='claimed') THEN
        RAISE EXCEPTION 'incorrect retirement of pending or prepared work';
    END IF;
END $$;
ROLLBACK;
