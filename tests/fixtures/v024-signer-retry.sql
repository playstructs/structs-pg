-- One local key, a valid paid packet and an ordinary request behind it.
SAVEPOINT fee_cases;
DELETE FROM signer.tx;
SELECT signer.tx_vault_ibc_transfer('1-990940','1-990940','channel-1','remote',1,
    'ibc/'||repeat('A',64),10,1,0,'memo');
SELECT signer.tx_player_update_name('1-990940','Queue test');
SET LOCAL ROLE structs_tsa;
DO $$
DECLARE inv uuid:=gen_random_uuid(); claim jsonb; packet integer; token uuid;
BEGIN
    PERFORM signer.sync_local_keys_v022(inv,'[{"name":"owner","address":"queuekeya"}]');
    PERFORM signer.reconcile_local_key_v022(inv,'queuekeya','structstestnet-111',4796000,4796000,
        '1-990940',33554431,false);
    claim:=signer.claim_transaction_v022(inv,true)->'transaction';
    IF claim->>'command' IS DISTINCT FROM 'vault-ibc-transfer' THEN
        RAISE EXCEPTION 'configured worker missed valid packet';
    END IF;
    packet:=(claim->>'id')::integer;
    token:=(claim->>'claim_token')::uuid;
    IF signer.v024_release_unsigned(packet,gen_random_uuid()) IS NOT FALSE
        OR signer.v024_release_unsigned(packet,token) IS NOT TRUE THEN
        RAISE EXCEPTION 'unsigned release ignored claim ownership';
    END IF;
    IF NOT EXISTS(SELECT FROM signer.tx WHERE id=packet AND status='pending' AND claim_token IS NULL
                  AND claim_inventory_id IS NULL AND account_id IS NULL) THEN
        RAISE EXCEPTION 'unpriced packet lost or still claimed';
    END IF;
    claim:=signer.claim_transaction_v022(inv,false)->'transaction';
    IF claim->>'command' IS DISTINCT FROM 'player-update-name' THEN
        RAISE EXCEPTION 'unpriced packet blocked following free request';
    END IF;
    IF signer.v024_release_unsigned(packet,token) IS NOT FALSE THEN
        RAISE EXCEPTION 'stale token released another claim';
    END IF;
END $$;
RESET ROLE;
ROLLBACK TO fee_cases;

SAVEPOINT depot_retry;
DELETE FROM signer.tx;
SELECT signer.tx_fleet_depot_buy('1-990940','12-990940',2,'uguild.0-990940',100,'land',0);
DO $$
DECLARE inv uuid:=gen_random_uuid(); claim jsonb; purchase integer; token uuid; previous uuid;
BEGIN
    PERFORM signer.sync_local_keys_v022(inv,'[{"name":"owner","address":"queuekeya"}]');
    PERFORM signer.reconcile_local_key_v022(inv,'queuekeya','structstestnet-111',4796000,4796000,
        '1-990940',33554431,false);
    claim:=signer.claim_transaction_v022(inv,false)->'transaction';
    purchase:=(claim->>'id')::integer;
    previous:=(claim->>'claim_token')::uuid;
    UPDATE structs.fleet_depot_listing SET stock=0 WHERE depot_id='12-990940' AND type_id=2;
    IF signer.v024_signing_context(purchase,990940)->>'request_state' IS DISTINCT FROM 'waiting' THEN
        RAISE EXCEPTION 'stock change expired a claimed purchase';
    END IF;
    IF signer.v024_release_unsigned(purchase,previous) IS NOT TRUE THEN
        RAISE EXCEPTION 'failed to release blocked purchase';
    END IF;
    IF signer.claim_transaction_v022(inv,false) IS NOT NULL OR
       NOT EXISTS (SELECT FROM signer.account WHERE id=990940 AND status='available') THEN
        RAISE EXCEPTION 'empty depot kept a signing account reserved';
    END IF;
    UPDATE structs.fleet_depot_listing SET stock=2 WHERE depot_id='12-990940' AND type_id=2;
    claim:=signer.claim_transaction_v022(inv,false)->'transaction';
    token:=(claim->>'claim_token')::uuid;
    IF (claim->>'id')::integer IS DISTINCT FROM purchase OR token IS NOT DISTINCT FROM previous
        OR signer.v024_release_unsigned(purchase,previous) THEN
        RAISE EXCEPTION 'restored purchase not reclaimed safely';
    END IF;
    PERFORM signer.save_signed_transaction_v022(purchase,token,'buy'::bytea,0,0,4796000,4796100);
    UPDATE structs.fleet_depot_listing SET stock=0 WHERE depot_id='12-990940' AND type_id=2;
    IF signer.v024_signing_context(purchase,990940)->>'request_state' IS DISTINCT FROM 'waiting'
       OR signer.v024_release_unsigned(purchase,token) THEN
        RAISE EXCEPTION 'prepared identity can be released';
    END IF;
    BEGIN
        PERFORM signer.begin_submission_v022(purchase,token);
        RAISE EXCEPTION 'permitted purchase without stock';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
    UPDATE structs.fleet_depot_listing SET stock=2,ask=101 WHERE depot_id='12-990940' AND type_id=2;
    IF signer.v024_signing_context(purchase,990940)->>'request_state' IS DISTINCT FROM 'expired' THEN
        RAISE EXCEPTION 'price above signed limit treated as a shortage';
    END IF;
    UPDATE structs.fleet_depot_listing SET ask=100 WHERE depot_id='12-990940' AND type_id=2;
    IF signer.begin_submission_v022(purchase,token) IS NOT TRUE THEN
        RAISE EXCEPTION 'failed to resume original delivery';
    END IF;
    IF signer.v024_release_unsigned(purchase,token) THEN RAISE EXCEPTION 'released a send marker'; END IF;
END $$;
ROLLBACK TO depot_retry;
