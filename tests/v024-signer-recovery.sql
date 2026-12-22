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

SELECT pg_temp.move_to(4795999);
INSERT INTO structs.substation(id,owner,deletion_pending) VALUES('4-990940','0-990940',FALSE);
UPDATE structs.guild SET entry_substation_id='4-990940' WHERE id='0-990940';
INSERT INTO structs.player_pending(primary_address,guild_id,pubkey,signature,username,pfp,pfp_client_render_attributes)
VALUES ('structs1'||repeat('p',38),'0-990940','02'||repeat('AB',32),repeat('CD',64),'New Player','avatar','{}');
CREATE TEMP TABLE saved AS SELECT id,gen_random_uuid() AS inventory FROM signer.tx
WHERE command='guild-membership-join-proxy' AND args->>0='structs1'||repeat('p',38);
GRANT SELECT ON saved TO structs_tsa;

SET LOCAL ROLE structs_tsa;
DO $$
DECLARE s record; claim jsonb;
BEGIN
    SELECT * INTO STRICT s FROM saved;
    PERFORM signer.sync_local_keys_v022(s.inventory,'[{"name":"owner","address":"queuekeyb"}]');
    PERFORM signer.reconcile_local_key_v022(s.inventory,'queuekeyb','structstestnet-111',4795999,4795999,
        '1-990941',33554431,FALSE);
    claim:=signer.claim_transaction_v022(s.inventory,false)->'transaction';
    IF claim->>'id' IS DISTINCT FROM s.id::text THEN RAISE EXCEPTION 'signup not claimed'; END IF;
    PERFORM signer.save_signed_transaction_v022(s.id,(claim->>'claim_token')::uuid,'legacy'::bytea,0,0,4795999,4796099);
END $$;
RESET ROLE;

CREATE FUNCTION pg_temp.abort_signup() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    PERFORM signer.abort_unsent_transaction_v022(t.id,t.claim_token,'expired')
    FROM signer.tx t JOIN saved USING(id);
END $$;
CREATE FUNCTION pg_temp.no_replacement() RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT FROM signer.v024_proxy_replacement r JOIN saved s ON r.original_id=s.id)
        OR EXISTS (SELECT FROM signer.tx WHERE object_id='0-990940' AND command='guild-membership-join-proxy' AND status='pending') THEN
        RAISE EXCEPTION 'unexpected replacement signup';
    END IF;
END $$;

SAVEPOINT prepared;
SELECT pg_temp.abort_signup();
SELECT pg_temp.no_replacement();
ROLLBACK TO prepared;

-- Losing readiness between preflight and cancellation must leave the
-- original identity intact, so the next worker pass can try again.
UPDATE sync_state.sync_cursor SET tip_height=4796000;
DO $$
BEGIN
    BEGIN
        PERFORM pg_temp.abort_signup();
        RAISE EXCEPTION 'cancelled while the index was crossing protocols';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
    IF NOT EXISTS (SELECT FROM signer.tx_submission s JOIN saved ON saved.id=s.tx_id WHERE state='prepared') THEN
        RAISE EXCEPTION 'lost the prepared signup while the index was behind';
    END IF;
END $$;
ROLLBACK TO prepared;

SELECT signer.begin_submission_v022(t.id,t.claim_token) FROM signer.tx t JOIN saved USING(id);
SELECT pg_temp.move_to(4796000);
DO $$
BEGIN
    BEGIN
        PERFORM pg_temp.abort_signup();
        RAISE EXCEPTION 'allowed cancellation after a send marker';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
    PERFORM pg_temp.no_replacement();
END $$;
ROLLBACK TO prepared;

SELECT pg_temp.move_to(4796000);
SAVEPOINT active;
UPDATE structs.player_pending SET username='Newer' WHERE primary_address='structs1'||repeat('p',38);
SELECT pg_temp.abort_signup();
SELECT pg_temp.no_replacement();
ROLLBACK TO active;
DELETE FROM structs.player_pending WHERE primary_address='structs1'||repeat('p',38);
SELECT pg_temp.abort_signup();
SELECT pg_temp.no_replacement();
ROLLBACK TO active;
UPDATE structs.substation SET deletion_pending=TRUE WHERE id='4-990940';
SELECT pg_temp.abort_signup();
SELECT pg_temp.no_replacement();
ROLLBACK TO active;
INSERT INTO structs.player_address(address,player_id,guild_id,status)
VALUES ('structs1'||repeat('p',38),'1-990940','0-990940','approved');
SELECT pg_temp.abort_signup();
SELECT pg_temp.no_replacement();
ROLLBACK TO active;
INSERT INTO signer.role_key_request(role_id,guild_id,username,permissions)
VALUES (990940,'0-990940','internal',33554431);
INSERT INTO signer.role_proxy_attempt(tx_id,role_id) SELECT id,990940 FROM saved;
SELECT pg_temp.abort_signup();
SELECT pg_temp.no_replacement();
ROLLBACK TO active;

SET LOCAL ROLE structs_tsa;
SELECT pg_temp.abort_signup();
SELECT pg_temp.abort_signup();
DO $$
DECLARE s record; fresh integer; claim jsonb;
BEGIN
    SELECT * INTO STRICT s FROM saved;
    SELECT next_tx.id INTO STRICT fresh FROM signer.v024_proxy_replacement r
    JOIN signer.tx t ON t.id=r.original_id JOIN signer.tx next_tx ON next_tx.id=r.replacement_id
    JOIN signer.tx_submission sub ON sub.tx_id=t.id
    WHERE t.id=s.id AND t.status='error' AND sub.state='cancelled' AND sub.send_started_at IS NULL
      AND next_tx.status='pending' AND next_tx.prepared_height=4796000 AND next_tx.account_id IS NULL
      AND next_tx.requested_player_id=t.requested_player_id AND next_tx.object_id=t.object_id
      AND next_tx.flags=t.flags AND next_tx.args=t.args AND next_tx.command=t.command;
    IF (SELECT count(*) FROM signer.tx WHERE object_id='0-990940' AND command='guild-membership-join-proxy')<>2
        OR signer.claim_transaction_v022(s.inventory,false) IS NOT NULL THEN
        RAISE EXCEPTION 'duplicate replacement or stale inventory accepted';
    END IF;
    PERFORM signer.reconcile_local_key_v022(s.inventory,'queuekeyb','structstestnet-111',4796000,4796000,
        '1-990941',33554431,FALSE);
    claim:=signer.claim_transaction_v022(s.inventory,false)->'transaction';
    IF claim->>'id' IS DISTINCT FROM fresh::text THEN RAISE EXCEPTION 'replacement not claimable'; END IF;
    PERFORM signer.save_signed_transaction_v022(fresh,(claim->>'claim_token')::uuid,'current'::bytea,0,0,4796000,4796100);
    IF signer.begin_submission_v022(fresh,(claim->>'claim_token')::uuid) IS NOT TRUE THEN
        RAISE EXCEPTION 'replacement did not receive a fresh send permit';
    END IF;
END $$;
RESET ROLE;
ROLLBACK;
