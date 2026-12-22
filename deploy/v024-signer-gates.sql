-- Deploy structs-pg:v024-signer-gates
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- Bind a supplied proof to an immutable opening. Eligibility, price, player
-- permissions and blockers are checked anew on claim, save and begin-send.
CREATE TABLE signer.v024_work_request (
    tx_id integer PRIMARY KEY REFERENCES signer.tx(id) ON DELETE CASCADE,
    chain_id text NOT NULL CHECK (chain_id='structstestnet-111'),
    owner_id varchar NOT NULL,
    object_id varchar NOT NULL,
    target_id varchar NOT NULL,
    category text NOT NULL CHECK (category IN ('MINE','REFINE','RAID','BUILD')),
    challenge bytea NOT NULL CHECK (octet_length(challenge)=32),
    start_height bigint NOT NULL,
    deadline numeric,
    attempt numeric,
    step integer
);
REVOKE ALL ON signer.v024_work_request FROM PUBLIC,structs_webapp,structs_tsa;
CREATE TRIGGER work_request_immutable BEFORE UPDATE ON signer.v024_work_request
FOR EACH ROW EXECUTE FUNCTION signer.registration_proof_immutable();

CREATE FUNCTION signer.v024_work_category(cmd text) RETURNS text
LANGUAGE sql IMMUTABLE STRICT AS $$
    SELECT CASE cmd WHEN 'struct-ore-mine-complete' THEN 'MINE' WHEN 'struct-ore-refine-complete' THEN 'REFINE'
                    WHEN 'planet-raid-complete' THEN 'RAID' WHEN 'struct-build-complete' THEN 'BUILD' END
$$;

CREATE FUNCTION signer.v024_depot_command(cmd text) RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT AS $$
    SELECT cmd IN ('fleet-depot-update-listing',
                   'substation-fleet-depot-connect',
                   'substation-fleet-depot-disconnect',
                   'fleet-depot-buy',
                   'fleet-depot-import',
                   'fleet-depot-sell',
                   'fleet-depot-sabotage',
                   'vault-send',
                   'vault-ibc-transfer')
$$;

CREATE FUNCTION signer.v024_work_state(t signer.tx, bind_request boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql STABLE SET search_path=pg_catalog,pg_temp AS $$
DECLARE
    w view.work_v024%ROWTYPE;
    category_name text:=signer.v024_work_category(t.command::text);
    receipt bytea;
BEGIN
    IF category_name IS NULL THEN RETURN 'ready'; END IF;
    IF t.module<>'structs' OR t.flags<>'{}'::jsonb OR jsonb_array_length(t.args)<>3
        OR t.args->>0 IS DISTINCT FROM t.object_id
        OR signer.v024_proof_shape(t.args->>1,t.args->>2) IS NOT TRUE THEN RETURN 'expired'; END IF;
    SELECT * INTO w FROM view.work_v024 j
      WHERE j.object_id=t.object_id AND j.category=category_name AND j.chain_id=t.chain_id;
    IF NOT FOUND OR w.challenge IS NULL OR w.proof_version IS DISTINCT FROM 1
        OR w.player_id IS NULL OR w.height<t.prepared_height THEN RETURN 'expired'; END IF;
    IF NOT bind_request AND NOT EXISTS (
        SELECT FROM signer.v024_work_request b WHERE b.tx_id=t.id
          AND (b.chain_id,b.owner_id,b.object_id,b.target_id,b.category,b.challenge,b.start_height,b.deadline,b.attempt,b.step)
              IS NOT DISTINCT FROM
              (w.chain_id,w.player_id,w.object_id,w.target_id,w.category,w.challenge,w.block_start,w.deadline,w.attempt,w.step)
    ) THEN RETURN 'expired'; END IF;
    receipt:=decode(t.args->>1,'hex');
    IF receipt<>sha256(w.challenge||structs.work_uint64((t.args->>2)::numeric)) THEN RETURN 'expired'; END IF;
    IF w.status IS DISTINCT FROM 'eligible' OR nullif(w.submission_blocker,'') IS NOT NULL OR w.work<=0
       OR w.height<w.first_legal_height OR w.score_limit IS NULL
       OR substring(receipt from 1 for 8)>structs.work_uint64(w.score_limit) THEN RETURN 'waiting'; END IF;
    RETURN 'ready';
END $$;

CREATE FUNCTION signer.v024_request_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE cmd text:=NEW.command;
BEGIN
    IF NEW.contract IS DISTINCT FROM 'v022-1' THEN RETURN NEW; END IF;
    IF signer.v024_depot_command(cmd) OR cmd IN ('permission-grant-on-object','permission-revoke-on-object',
       'permission-set-on-object','permission-guild-rank-set','permission-guild-rank-revoke') THEN
        IF signer.v024_depot_check(NEW,NULL) IS NOT TRUE THEN
            RAISE EXCEPTION 'invalid depot, custody or permission request' USING ERRCODE='22023';
        END IF;
    END IF;
    IF signer.v024_markets_check(NEW,NULL) IS NOT TRUE THEN
        RAISE EXCEPTION 'invalid provider, agreement or wallet request' USING ERRCODE='22023';
    END IF;
    IF signer.v024_work_category(cmd) IS NOT NULL AND NEW.prepared_height>=4796000 THEN
        IF signer.v024_work_state(NEW,true)<>'ready' THEN
            RAISE EXCEPTION 'completion requires a current eligible job and matching proof' USING ERRCODE='22023';
        END IF;
        INSERT INTO signer.v024_work_request
            SELECT NEW.id,chain_id,player_id,object_id,target_id,category,challenge,block_start,deadline,attempt,step
            FROM view.work_v024 WHERE object_id=NEW.object_id AND category=signer.v024_work_category(cmd)
                AND chain_id=NEW.chain_id AND height=NEW.prepared_height;
        IF NOT FOUND THEN RAISE EXCEPTION 'work opening changed during enqueue' USING ERRCODE='55000'; END IF;
    END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER v024_request_guard AFTER INSERT ON signer.tx
FOR EACH ROW EXECUTE FUNCTION signer.v024_request_guard();

-- Preserve invoker access to candidate accounts and all existing grants.
-- Scoped callers may ask for a decision on an existing authorized role.
-- No caller-supplied transaction, address, proof or flags enter the definer.
CREATE FUNCTION signer.v024_account_allowed(_tx_id integer, _account_id integer)
RETURNS boolean LANGUAGE plpgsql STABLE STRICT SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE t signer.tx%ROWTYPE; addr varchar; cmd text;
BEGIN
    SELECT * INTO t FROM signer.tx WHERE id=_tx_id AND contract='v022-1'
      AND chain_id='structstestnet-111';
    IF NOT FOUND THEN RETURN false; END IF;
    SELECT a.address INTO addr FROM signer.role r
    JOIN signer.account a ON a.role_id=r.id AND a.id=_account_id
    JOIN structs.player_address pa ON pa.address=a.address AND pa.status='approved' AND pa.player_id=r.player_id
    WHERE r.player_id=t.requested_player_id AND r.status='ready'
      AND EXISTS (SELECT FROM signer.tx_authority rule WHERE rule.tx_id=t.id);
    IF NOT FOUND THEN RETURN false; END IF;
    cmd:=t.command;
    IF signer.v024_work_category(cmd) IS NOT NULL THEN
        RETURN t.prepared_height>=4796000 AND signer.v024_work_state(t)='ready';
    ELSIF signer.v024_depot_command(cmd) OR cmd IN ('permission-grant-on-object','permission-revoke-on-object',
        'permission-set-on-object','permission-guild-rank-set','permission-guild-rank-revoke') THEN
        RETURN signer.v024_depot_check(t,addr);
    ELSIF cmd='address-revoke' THEN
        -- Resolve asset_owner under the existing stored-account gate. A
        -- scoped caller does not need access to the full economic owner view.
        RETURN signer.v024_markets_check(t,addr) AND
            signer.transaction_authority_check(addr,t.requested_player_id,'address-owner',t.args->>0,8);
    ELSIF cmd LIKE 'agreement-%' OR cmd LIKE 'provider-%' OR cmd='player-send' THEN
        RETURN signer.v024_markets_check(t,addr);
    END IF;
    RETURN false;
END $$;

CREATE OR REPLACE FUNCTION signer.authorized_accounts_v022(_tx_id integer)
RETURNS TABLE(account_id integer,address varchar,status structs.signer_account_status)
LANGUAGE plpgsql STABLE SET search_path=pg_catalog,pg_temp AS $$
DECLARE cmd text; prepared bigint; gated boolean:=false;
BEGIN
    SELECT t.command,t.prepared_height INTO cmd,prepared FROM signer.tx t WHERE t.id=_tx_id AND t.contract='v022-1';
    IF NOT FOUND THEN RETURN; END IF;
    IF NOT signer.v024_active() THEN
        IF signer.v024_depot_command(cmd) OR cmd='provider-recover-balance' THEN RETURN; END IF;
    ELSIF signer.v024_depot_command(cmd) THEN
        RETURN QUERY SELECT a.id,a.address,a.status FROM signer.role r
        JOIN signer.account a ON a.role_id=r.id
        JOIN structs.player_address pa ON pa.address=a.address AND pa.status='approved' AND pa.player_id=r.player_id
        JOIN signer.tx t ON t.requested_player_id=r.player_id AND t.id=_tx_id
        WHERE r.status='ready' AND EXISTS (SELECT FROM signer.tx_authority rule WHERE rule.tx_id=t.id)
          AND signer.v024_account_allowed(t.id,a.id);
        RETURN;
    ELSE
        IF prepared<4796000 AND cmd='address-register' THEN RETURN; END IF;
        gated:=signer.v024_work_category(cmd) IS NOT NULL OR cmd LIKE 'agreement-%' OR cmd LIKE 'provider-%'
          OR cmd IN ('address-revoke','player-send','permission-grant-on-object','permission-revoke-on-object',
            'permission-set-on-object','permission-guild-rank-set','permission-guild-rank-revoke');
    END IF;
    RETURN QUERY
    SELECT a.id,a.address,a.status
    FROM signer.tx t
    JOIN signer.role r ON r.player_id=t.requested_player_id AND r.status='ready'
    JOIN signer.account a ON a.role_id=r.id
    JOIN structs.player_address pa ON pa.address=a.address AND pa.status='approved'
        AND pa.player_id=t.requested_player_id
    WHERE t.id=_tx_id AND t.contract='v022-1' AND t.command<>'player-resume'
      AND CASE WHEN t.command::text LIKE 'guild-membership-%'
          THEN signer.MEMBERSHIP_CONTEXT_CHECK(t.id,a.address) ELSE TRUE END
      AND CASE WHEN t.command::text LIKE 'allocation-%' OR (t.command::text LIKE 'substation-%'
          AND t.command NOT IN ('substation-update-name','substation-update-pfp'))
          THEN EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id
              AND rule.check_type='energy' AND rule.object_id=t.object_id) ELSE TRUE END
      AND CASE WHEN t.command IN ('player-update-name','player-update-pfp','player-update-pfp-cr-attributes',
          'planet-update-name','substation-update-name','substation-update-pfp')
          THEN signer.COSMETIC_CONTEXT_CHECK(t.id) AND EXISTS (SELECT 1 FROM signer.tx_authority rule
              WHERE rule.tx_id=t.id AND rule.object_id=t.args->>0 AND rule.check_type IN ('ugc','energy')) ELSE TRUE END
      AND (t.command<>'address-register' OR signer.REGISTRATION_CONTEXT_CHECK(t.id))
      AND (t.command NOT IN ('address-revoke','player-update-primary-address') OR signer.ADDRESS_MANAGEMENT_CHECK(t.id))
      AND EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id)
      AND NOT EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id
          AND (CASE WHEN rule.check_type='registered' THEN
              rule.object_id=t.requested_player_id AND signer.REGISTERED_REACTOR_CHECK(t.id,a.address)
          WHEN rule.check_type='ugc' THEN
              rule.object_id=t.args->>0 AND signer.UGC_PERMISSION_CHECK(a.address,rule.object_id)
          WHEN rule.check_type='station-connection' THEN signer.STATION_CONNECTION_CHECK(a.address,rule.object_id)
          WHEN rule.check_type='energy' THEN
              rule.object_id=t.object_id AND signer.ENERGY_CONTEXT_CHECK(t.id,a.address)
          WHEN rule.check_type IN ('permission-address','permission-object') THEN
              signer.PERMISSION_MUTATION_CHECK(a.address,rule.check_type,rule.object_id,
                  rule.subject_id,rule.operation,rule.permission)
          WHEN gated AND t.command='address-revoke' AND rule.check_type='address-owner' THEN
              -- v024_account_allowed verifies this exact rule for the key.
              rule.object_id=t.args->>0 AND rule.permission=8 AND rule.subject_id='' AND rule.operation=''
          ELSE signer.TRANSACTION_AUTHORITY_CHECK(a.address,t.requested_player_id,
              rule.check_type,rule.object_id,rule.permission) END) IS DISTINCT FROM TRUE)
      AND CASE WHEN gated THEN signer.v024_account_allowed(t.id,a.id) ELSE TRUE END;
END $$;

-- A single snapshot covers readiness and the exact account. Pool capacity
-- checks may simulate pending requests. They never receive a send permit.
CREATE FUNCTION signer.v024_signing_context(_tx_id integer,_account_id integer) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE r record; t signer.tx%ROWTYPE; decision text:='waiting';
BEGIN
    SELECT * INTO r FROM structs.api_readiness();
    SELECT * INTO t FROM signer.tx WHERE id=_tx_id AND contract='v022-1' AND chain_id=r.chain_id
      AND (status='pending' OR (status='claimed' AND account_id=_account_id));
    IF FOUND AND r.transaction_ready THEN
        IF (r.protocol='v0.24.0' AND t.prepared_height<4796000 AND
              (t.command='address-register' OR signer.v024_work_category(t.command::text) IS NOT NULL))
          OR EXISTS(SELECT FROM signer.tx_submission s WHERE s.tx_id=t.id AND s.state='prepared'
              AND (signer.protocol_at(s.chain_id,s.source_height) IS DISTINCT FROM r.protocol
                OR (s.timeout_height>0 AND s.timeout_height<=r.indexed_height::bigint))) THEN
            decision:='expired';
        ELSIF EXISTS (SELECT FROM signer.authorized_accounts_v022(_tx_id) a WHERE a.account_id=_account_id) THEN
            IF t.status='pending' OR signer.v024_claim_key_ready(t,r.protocol) THEN
                decision:='ready';
            END IF;
        ELSIF t.status='claimed' AND t.command IN ('fleet-depot-buy','fleet-depot-import','fleet-depot-sell')
          AND EXISTS (
            SELECT FROM signer.account a JOIN signer.role role ON role.id=a.role_id
            WHERE a.id=_account_id AND a.status='signing' AND role.status='ready'
              AND role.player_id=t.requested_player_id
              AND EXISTS (SELECT FROM signer.tx_authority rule WHERE rule.tx_id=t.id)
              AND signer.v024_depot_check(t,a.address,true)
          ) THEN
            -- An unchanged valid trade may need more stock, power or funds.
            -- Neither save nor begin-send ever accepts this weaker condition.
            decision:='waiting';
        ELSE
            IF r.protocol='v0.24.0' AND signer.v024_work_category(t.command::text) IS NOT NULL THEN
                decision:=signer.v024_work_state(t);
                IF decision<>'ready' THEN
                    RETURN to_jsonb(r)||jsonb_build_object('request_state',decision);
                END IF;
            END IF;
            decision:=CASE WHEN t.status='claimed' AND NOT EXISTS (
                SELECT FROM signer.tx_submission s WHERE s.tx_id=t.id AND s.state<>'prepared'
            ) THEN 'expired' ELSE 'waiting' END;
        END IF;
    END IF;
    RETURN to_jsonb(r)||jsonb_build_object('request_state',decision);
END $$;

-- Return the original request to the queue only before a signed identity
-- exists. The tx lock serializes with save, and clearing the token invalidates
-- any in-flight result. Old unsigned claims lack keyring provenance.
CREATE FUNCTION signer.v024_release_unsigned(_tx_id integer,_claim_token uuid) RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE t signer.tx%ROWTYPE;
BEGIN
    SELECT * INTO t FROM signer.tx WHERE id=_tx_id AND contract='v022-1' AND status='claimed'
        AND claim_token=_claim_token FOR UPDATE;
    IF NOT FOUND OR (t.claim_inventory_id IS NOT NULL AND t.command NOT IN (
              'guild-create','reactor-restart','vault-ibc-transfer',
              'fleet-depot-buy','fleet-depot-import','fleet-depot-sell'))
       OR EXISTS (SELECT FROM signer.tx_submission s WHERE s.tx_id=t.id) THEN
        RETURN false;
    END IF;
    UPDATE signer.account SET status='available',updated_at=now() WHERE id=t.account_id AND status='signing';
    IF NOT FOUND THEN RETURN false; END IF;
    UPDATE signer.tx SET status='pending',account_id=NULL,claim_token=NULL,claim_inventory_id=NULL,
        updated_at=now() WHERE id=t.id;
    RETURN true;
END $$;
REVOKE ALL ON FUNCTION signer.v024_release_unsigned(integer,uuid) FROM PUBLIC,structs_webapp;
GRANT EXECUTE ON FUNCTION signer.v024_release_unsigned(integer,uuid) TO structs_tsa;

-- An unsigned join keeps its proof and is checked against the current
-- guild, account and nonce. Retire obsolete registration and work evidence.
CREATE TABLE signer.v024_retirement (
    tx_id integer PRIMARY KEY REFERENCES signer.tx(id) ON DELETE RESTRICT
);
REVOKE ALL ON signer.v024_retirement FROM PUBLIC,structs_webapp,structs_tsa;
CREATE TRIGGER retirement_immutable BEFORE UPDATE OR DELETE ON signer.v024_retirement
FOR EACH ROW EXECUTE FUNCTION signer.registration_proof_immutable();

-- Only maintenance touches this cursor. Lock a single page before evaluating
-- work proofs. Advance past valid requests and revisit skipped locks on wrap.
CREATE TABLE signer.v024_retirement_cursor (
    singleton boolean PRIMARY KEY CHECK (singleton), last_id integer NOT NULL
);
INSERT INTO signer.v024_retirement_cursor VALUES (true,0);
REVOKE ALL ON signer.v024_retirement_cursor FROM PUBLIC,structs_webapp,structs_tsa;
CREATE INDEX signer_tx_v024_retirement_idx ON signer.tx(id)
    WHERE contract='v022-1' AND status='pending' AND chain_id='structstestnet-111'
          AND claim_token IS NULL AND account_id IS NULL
          AND command IN ('address-register','struct-ore-mine-complete','struct-ore-refine-complete',
                            'planet-raid-complete','struct-build-complete','fleet-depot-sell','vault-ibc-transfer');

CREATE FUNCTION signer.v024_retire_pending() RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE previous integer; current_height bigint; current_nanos numeric; final_id integer;
BEGIN
    SELECT c.height,extract(epoch FROM c.block_time)*1000000000+c.submicrosecond_nanos INTO current_height,current_nanos
    FROM structs.api_readiness() r JOIN structs.production_clock c
      ON c.chain_id=r.chain_id AND c.height=r.indexed_height::bigint
    WHERE r.transaction_ready AND r.chain_id='structstestnet-111' AND r.protocol='v0.24.0'
      AND c.height>=4796000;
    IF NOT FOUND THEN RETURN; END IF;
    SELECT last_id INTO previous FROM signer.v024_retirement_cursor FOR UPDATE SKIP LOCKED;
    IF NOT FOUND THEN RETURN; END IF;

    WITH page AS MATERIALIZED (
        SELECT q.id,q AS request FROM signer.tx q
        WHERE q.id>previous AND q.contract='v022-1' AND q.status='pending' AND q.chain_id='structstestnet-111'
          AND q.claim_token IS NULL AND q.account_id IS NULL
          AND q.command IN ('address-register','struct-ore-mine-complete','struct-ore-refine-complete',
                            'planet-raid-complete','struct-build-complete','fleet-depot-sell','vault-ibc-transfer')
        ORDER BY q.id LIMIT 32 FOR UPDATE SKIP LOCKED
    ), expired AS (
        -- A sale must still be valid at the earliest next execution.
        -- Packet heights belong to the other chain. Only absolute time is comparable.
        SELECT p.id FROM page p
        WHERE NOT EXISTS (SELECT FROM signer.tx_submission s WHERE s.tx_id=p.id)
          AND CASE (p.request).command
            WHEN 'fleet-depot-sell' THEN current_height >= ((p.request).args->>4)::numeric+3600
            WHEN 'vault-ibc-transfer' THEN
              ((p.request).flags->>'packet-timeout-timestamp')::numeric BETWEEN 1 AND current_nanos
            WHEN 'address-register' THEN (p.request).prepared_height<4796000
            ELSE (p.request).prepared_height<4796000 OR signer.v024_work_state(p.request)='expired'
          END
    ), retired AS (
        UPDATE signer.tx t SET status='error',updated_at=now(),
            output=CASE t.command WHEN 'fleet-depot-sell' THEN 'Sale reference expired'
                      WHEN 'vault-ibc-transfer' THEN 'Packet timeout timestamp elapsed'
                      ELSE 'Fresh registration or work proof required' END
        FROM expired e WHERE t.id=e.id RETURNING t.id
    ), receipts AS (
        INSERT INTO signer.v024_retirement SELECT id FROM retired
    )
    SELECT CASE WHEN count(*)=32 THEN max(id) ELSE 0 END INTO final_id FROM page;
    IF previous<>final_id THEN UPDATE signer.v024_retirement_cursor SET last_id=final_id; END IF;
END $$;

REVOKE ALL ON FUNCTION signer.v024_signing_context(integer,integer),signer.v024_request_guard(),
    signer.v024_work_state(signer.tx,boolean),signer.v024_retire_pending() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION signer.v024_signing_context(integer,integer),signer.v024_retire_pending() TO structs_tsa;

-- The strict admission/delivery JSON is unchanged. Correlate only
-- successful, indexed messages at exactly the committed block hash.
CREATE VIEW signer.v024_submission_effect AS
SELECT s.tx_id,s.tx_hash,s.state,s.deliver_tx->>'code' AS execution_code,
       b.height AS indexed_height,e.msg_index,e.event_index,e.event_type,e.payload,
       packet.source_channel,packet.sequence,receipt.kind AS packet_result,
       receipt.ack_success,receipt.ack_error,receipt.refunded
FROM signer.tx_submission s
LEFT JOIN sync_state.block_log b ON b.chain_id=s.chain_id AND b.height=(s.deliver_tx->>'height')::bigint
 AND b.block_hash=s.deliver_tx->>'block_hash' AND s.deliver_tx->>'code'='0'
LEFT JOIN sync_state.v024_event e ON e.chain_id=b.chain_id AND e.block_height=b.height AND e.block_hash=b.block_hash
 AND e.phase=2 AND e.tx_index=(s.deliver_tx->>'index')::integer AND e.msg_index IN (0,-1)
LEFT JOIN structs.ibc_packet_event packet ON packet.chain_id=b.chain_id AND packet.height=b.height
 AND packet.tx_index=(s.deliver_tx->>'index')::integer AND packet.kind='send_packet' AND packet.msg_index IN (0,-1)
LEFT JOIN structs.ibc_packet_event receipt ON receipt.chain_id=packet.chain_id AND receipt.source_channel=packet.source_channel
 AND receipt.sequence=packet.sequence AND receipt.kind IN ('timeout_packet','acknowledge_packet');
REVOKE ALL ON signer.v024_submission_effect FROM PUBLIC;
GRANT SELECT ON signer.v024_submission_effect TO structs_tsa;
COMMIT;
