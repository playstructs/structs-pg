-- Deploy structs-pg:v024-signer-context
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- Replace in place so existing dependencies, ownership and grants survive.
-- Require each overload before CREATE OR REPLACE can assign default grants.
DO $check$
BEGIN
    PERFORM 'signer.create_transaction_v022(character varying,character varying,structs.signer_tx_module,structs.signer_tx_type,jsonb,jsonb,jsonb)'::regprocedure,
            'signer.claim_transaction_v022()'::regprocedure,
            'signer.request_account_v022(integer,numeric,integer,uuid,text)'::regprocedure,
            'signer.claim_account_v022()'::regprocedure,
            'signer.reconcile_local_key_v022(uuid,character varying,text,bigint,bigint,character varying,numeric,boolean)'::regprocedure,
            'signer.claim_transaction_v022(uuid)'::regprocedure,
            'signer.request_pool_account_v022(uuid,integer,integer,integer,numeric,integer,uuid,jsonb)'::regprocedure,
            'signer.prepare_role_key_v022(integer,integer)'::regprocedure,
            'signer.bind_role_key_v022(integer,uuid,character varying,character varying,character varying)'::regprocedure,
            'signer.activate_role_key_v022(integer,uuid,character varying,bigint,bigint)'::regprocedure,
            'signer.request_role_v022(character varying,character varying,integer,uuid)'::regprocedure,
            'signer.save_signed_transaction_v022(integer,uuid,bytea,numeric,numeric,numeric,numeric)'::regprocedure,
            'signer.begin_submission_v022(integer,uuid)'::regprocedure;
END $check$;

-- Remember the keyring that claimed the request. Old, unbound claims can
-- finish on the legacy protocol. No volume may inherit another's observation.
ALTER TABLE signer.tx ADD COLUMN claim_inventory_id uuid;
CREATE FUNCTION signer.v024_claim_key_ready(t signer.tx, era text)
RETURNS boolean LANGUAGE sql STABLE STRICT SET search_path=pg_catalog,pg_temp AS $$
    SELECT CASE WHEN t.claim_inventory_id IS NULL THEN era='v0.22.0'
        ELSE EXISTS (
            SELECT FROM signer.account a JOIN signer.local_key k ON k.address=a.address
            WHERE a.id=t.account_id AND a.status='signing'
              AND k.inventory_id=t.claim_inventory_id AND k.present AND k.state='ready'
              AND k.chain_id=t.chain_id AND k.player_id=t.requested_player_id
              AND k.observed_at>now()-interval '120 seconds'
              AND signer.protocol_at(k.chain_id,k.source_height)=era
              AND signer.protocol_at(k.chain_id,k.observed_height)=era
        ) END
$$;
REVOKE ALL ON FUNCTION signer.v024_claim_key_ready(signer.tx,text) FROM PUBLIC,structs_tsa,structs_webapp;

CREATE OR REPLACE FUNCTION signer.create_transaction_v022(_player_id character varying, _object_id character varying, _module structs.signer_tx_module, _command structs.signer_tx_type, _args jsonb, _flags jsonb, _checks jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
DECLARE
    _context RECORD;
    _tx signer.tx%ROWTYPE;
BEGIN
    IF _player_id IS NULL OR NOT EXISTS (SELECT 1 FROM structs.player WHERE id=_player_id) THEN
        RAISE EXCEPTION 'requested signing player does not exist' USING ERRCODE='22023';
    END IF;
    -- Strings survive JSON/CLI transport without jq or JavaScript number loss.
    IF _args IS NULL OR jsonb_typeof(_args) <> 'array' THEN
        RAISE EXCEPTION 'transaction args must be a string array' USING ERRCODE='22023';
    END IF;
    IF jsonb_array_length(_args)>64 OR EXISTS (SELECT 1 FROM jsonb_array_elements(_args) a WHERE jsonb_typeof(a)<>'string') THEN
        RAISE EXCEPTION 'transaction args must be at most 64 exact strings' USING ERRCODE='22023';
    END IF;
    IF _flags IS NULL OR jsonb_typeof(_flags)<>'object' THEN
        RAISE EXCEPTION 'transaction flags must be a string object' USING ERRCODE='22023';
    END IF;
    IF (SELECT count(*) FROM jsonb_each(_flags))>64 OR EXISTS (
        SELECT 1 FROM jsonb_each(_flags) f WHERE jsonb_typeof(f.value)<>'string'
        OR f.key !~ '^[a-z][a-z0-9-]*$'
        OR f.key IN ('from','chain-id','node','home','yes','generate-only','offline','output',
            'broadcast-mode','gas','gas-adjustment','fees','gas-prices','timeout-height',
            'account-number','sequence','sign-mode','fee-payer','fee-granter',
            'unordered','timeout-duration','aux','ledger','tip','dry-run')
        OR f.key LIKE 'keyring-%'
    ) THEN
        RAISE EXCEPTION 'invalid or worker-controlled transaction flags' USING ERRCODE='22023';
    END IF;
    IF _checks IS NULL OR jsonb_typeof(_checks)<>'array' THEN
        RAISE EXCEPTION 'transaction requires explicit authority checks' USING ERRCODE='22023';
    END IF;
    IF jsonb_array_length(_checks) NOT BETWEEN 1 AND 8 OR EXISTS (
        SELECT 1 FROM jsonb_array_elements(_checks) c WHERE jsonb_typeof(c)<>'object'
            OR NOT c ?& ARRAY['check_type','object_id','permission']
            OR CASE WHEN c->>'check_type' IN ('permission-address','permission-object') THEN
                NOT c ?& ARRAY['subject_id','operation']
                OR jsonb_typeof(c->'subject_id')<>'string' OR jsonb_typeof(c->'operation')<>'string'
                OR (c - ARRAY['check_type','object_id','permission','subject_id','operation']) <> '{}'::jsonb
            ELSE (c - ARRAY['check_type','object_id','permission']) <> '{}'::jsonb END
            OR jsonb_typeof(c->'check_type')<>'string' OR jsonb_typeof(c->'object_id')<>'string'
            OR jsonb_typeof(c->'permission')<>'number'
            OR (c->>'permission') !~ '^(0|[1-9][0-9]{0,7})$'
    ) THEN
        RAISE EXCEPTION 'invalid transaction authority checks' USING ERRCODE='22023';
    END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol<>COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported') THEN
        RAISE EXCEPTION 'v0.22 indexed transaction context is not ready' USING ERRCODE='55000';
    END IF;
    INSERT INTO signer.tx(object_id,permission_requirement,module,command,args,flags,
        contract,requested_player_id,chain_id,prepared_height)
    VALUES(_object_id,0,_module,_command,_args,_flags,'v022-1',_player_id,_context.chain_id,_context.indexed_height::bigint)
    RETURNING * INTO _tx;
    INSERT INTO signer.tx_authority(tx_id,check_type,object_id,permission,subject_id,operation)
    SELECT _tx.id,c->>'check_type',c->>'object_id',(c->>'permission')::int,
        COALESCE(c->>'subject_id',''),COALESCE(c->>'operation','')
    FROM jsonb_array_elements(_checks) c;
    -- Kept for existing queue readers; selection uses each independent rule.
    UPDATE signer.tx SET permission_requirement=(SELECT bit_or(permission) FROM signer.tx_authority WHERE tx_id=_tx.id)
    WHERE id=_tx.id RETURNING * INTO _tx;
    RETURN to_jsonb(_tx);
END
$function$;

CREATE OR REPLACE FUNCTION signer.claim_transaction_v022()
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$
DECLARE
    _context RECORD;
    _tx signer.tx%ROWTYPE;
    _account signer.account%ROWTYPE;
    _visited INTEGER[] := ARRAY[]::INTEGER[];
    _attempt INTEGER;
BEGIN
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol<>COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported') THEN RETURN NULL; END IF;
    -- Another worker can lock a key after eligibility was read. Skip that
    -- request and consider a bounded number of other ready requests this call.
    FOR _attempt IN 1..32 LOOP
        -- Select one row at a time: a cursor loop may prefetch/lock other
        -- players' requests before returning its first successful claim.
        SELECT t.* INTO _tx FROM signer.tx t
        WHERE t.status='pending' AND t.contract='v022-1' AND t.id<>ALL(_visited)
          AND t.chain_id=_context.chain_id AND t.prepared_height<=_context.indexed_height::bigint
          AND EXISTS (SELECT 1 FROM signer.AUTHORIZED_ACCOUNTS_V022(t.id) a WHERE a.status='available')
        ORDER BY t.updated_at,t.id LIMIT 1 FOR UPDATE OF t SKIP LOCKED;
        IF NOT FOUND THEN RETURN NULL; END IF;
        _visited := array_append(_visited,_tx.id);
        SELECT a.* INTO _account FROM signer.account a
        JOIN signer.AUTHORIZED_ACCOUNTS_V022(_tx.id) eligible ON eligible.account_id=a.id
        WHERE a.status='available' ORDER BY a.updated_at,a.id
        LIMIT 1 FOR UPDATE OF a SKIP LOCKED;
        IF NOT FOUND THEN CONTINUE; END IF;
        UPDATE signer.account SET status='signing',updated_at=NOW() WHERE id=_account.id RETURNING * INTO _account;
        UPDATE signer.tx SET status='claimed',account_id=_account.id,claim_token=gen_random_uuid(),updated_at=NOW()
        WHERE id=_tx.id RETURNING * INTO _tx;
        RETURN jsonb_build_object('transaction',to_jsonb(_tx),'account',to_jsonb(_account));
    END LOOP;
    RETURN NULL;
END
$function$;

CREATE OR REPLACE FUNCTION signer.request_account_v022(_role_id integer, _permissions numeric, _max_accounts integer, _request_id uuid, _source text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _role signer.role%ROWTYPE; _saved signer.account_request%ROWTYPE; _account_id INTEGER; _context RECORD;
BEGIN
    PERFORM signer.PERMISSION_ARGUMENT(_permissions);
    IF _max_accounts IS NULL OR _max_accounts NOT BETWEEN 1 AND 40 OR _request_id IS NULL OR _source IS NULL OR _source NOT IN ('manual','queue') THEN
        RAISE EXCEPTION 'key request requires an explicit pool limit between 1 and 40, request UUID and source' USING ERRCODE='22023';
    END IF;
    SELECT * INTO _role FROM signer.role WHERE id=_role_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'key request role does not exist' USING ERRCODE='22023'; END IF;
    SELECT * INTO _saved FROM signer.account_request WHERE request_id=_request_id;
    IF FOUND THEN
        IF (_saved.role_id,_saved.permissions,_saved.max_accounts,_saved.source)
            IS DISTINCT FROM (_role_id,_permissions,_max_accounts,_source) THEN
            RAISE EXCEPTION 'key request UUID already identifies a different request' USING ERRCODE='55000';
        END IF;
        RETURN signer.ACCOUNT_REQUEST_V022(_saved.account_id);
    END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _role.status IS DISTINCT FROM 'ready'::structs.signer_role_status OR _role.player_id IS NULL
        OR NOT EXISTS (SELECT 1 FROM structs.player WHERE id=_role.player_id)
        OR _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol IS DISTINCT FROM COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported') THEN
        RETURN NULL;
    END IF;
    -- Queue growth is bounded by keys carrying the copied grant, not legacy
    -- keys that cannot perform that work. Count supersets and unfinished
    -- registrations too; the role lock serializes concurrent requests.
    -- Manual requests retain their original total-role ceiling.
    IF (SELECT count(*) FROM (
        SELECT 1 FROM signer.account a
        LEFT JOIN structs.permission p ON p.id='8-' || a.address || '@0'
        LEFT JOIN signer.account_request q ON q.account_id=a.id
        WHERE a.role_id=_role_id AND (_source='manual'
            OR (p.val::bigint & _permissions::bigint)=_permissions::bigint
            OR (a.status IN ('stub','generating','pending')
                AND (q.permissions::bigint & _permissions::bigint)=_permissions::bigint))
        LIMIT _max_accounts
    ) pool)>=_max_accounts THEN RETURN NULL; END IF;
    INSERT INTO signer.account(role_id,status) VALUES(_role_id,'stub') RETURNING id INTO _account_id;
    INSERT INTO signer.account_request(account_id,request_id,role_id,player_id,permissions,max_accounts,source)
    VALUES(_account_id,_request_id,_role_id,_role.player_id,_permissions,_max_accounts,_source);
    RETURN signer.ACCOUNT_REQUEST_V022(_account_id);
END
$function$;

CREATE OR REPLACE FUNCTION signer.claim_account_v022()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _account_id INTEGER; _context RECORD;
BEGIN
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol IS DISTINCT FROM COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported') THEN RETURN NULL; END IF;
    SELECT a.id INTO _account_id FROM signer.account a
    JOIN signer.account_request q ON q.account_id=a.id AND q.role_id=a.role_id
    JOIN signer.role r ON r.id=q.role_id AND r.player_id=q.player_id AND r.status='ready'
    WHERE a.status='stub' ORDER BY a.created_at,a.id LIMIT 1 FOR UPDATE OF a SKIP LOCKED;
    IF NOT FOUND THEN RETURN NULL; END IF;
    UPDATE signer.account SET status='generating',updated_at=NOW() WHERE id=_account_id;
    RETURN signer.ACCOUNT_REQUEST_V022(_account_id);
END
$function$;

CREATE OR REPLACE FUNCTION signer.reconcile_local_key_v022(_inventory_id uuid, _address character varying, _chain_id text, _source_height bigint, _observed_height bigint, _player_id character varying, _permissions numeric, _held boolean)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _context RECORD; _account signer.account%ROWTYPE; _role_id INTEGER; _state TEXT;
BEGIN
    IF _chain_id IS DISTINCT FROM 'structstestnet-111' OR _source_height IS NULL OR _source_height<3353000
        OR _observed_height IS NULL OR _observed_height<_source_height OR _observed_height>_source_height+5
        OR _player_id IS NULL OR (_player_id<>'' AND _player_id !~ '^1-[1-9][0-9]*$')
        OR _permissions IS NULL OR _permissions<>trunc(_permissions) OR _permissions NOT BETWEEN 0 AND 33554431
        OR _held IS NULL THEN
        RAISE EXCEPTION 'invalid current local key observation' USING ERRCODE='22023';
    END IF;
    PERFORM 1 FROM signer.local_key WHERE inventory_id=_inventory_id AND address=_address AND present FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'key is absent from local inventory' USING ERRCODE='55000'; END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    _state := CASE WHEN _held THEN 'held' WHEN _player_id='' OR _permissions=0 THEN 'unregistered'
        ELSE 'waiting-index' END;
    IF NOT _held AND _player_id<>'' AND _permissions>0
        AND _context.transaction_ready AND _context.chain_id=_chain_id AND _context.protocol=COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported')
        AND _context.indexed_height::bigint BETWEEN _source_height AND _source_height+5
        AND signer.protocol_at(_chain_id,_source_height)=_context.protocol
        AND signer.protocol_at(_chain_id,_observed_height)=_context.protocol
        AND EXISTS (SELECT 1 FROM structs.player_address pa JOIN structs.permission p
            ON p.id='8-' || pa.address || '@0' AND p.val=_permissions
            WHERE pa.address=_address AND pa.status='approved' AND pa.player_id=_player_id)
        AND NOT EXISTS (SELECT 1 FROM structs.vault WHERE address=_address) THEN
        -- Different surviving keys may all restore the same missing role.
        PERFORM pg_advisory_xact_lock(hashtextextended('tsa-player:' || _player_id,0));
        SELECT * INTO _account FROM signer.account WHERE address=_address FOR UPDATE;
        IF FOUND THEN
            -- Never reset a lease, detach registration evidence, or overwrite a
            -- historical role because an address has since changed ownership.
            IF NOT EXISTS (SELECT 1 FROM signer.role WHERE id=_account.role_id AND status='ready' AND player_id=_player_id) THEN
                _state := 'conflict';
            ELSIF _account.status IN ('available','signing') THEN _state := 'ready';
            ELSE _state := 'waiting-registration'; END IF;
        ELSE
            SELECT id INTO _role_id FROM signer.role WHERE player_id=_player_id AND status='ready' ORDER BY id LIMIT 1;
            IF NOT FOUND THEN
                IF EXISTS (SELECT 1 FROM signer.role WHERE player_id=_player_id) THEN
                    _state := 'conflict';
                ELSE
                    INSERT INTO signer.role(player_id,guild_id,status)
                        SELECT id,guild_id,'ready' FROM structs.player WHERE id=_player_id RETURNING id INTO _role_id;
                END IF;
            END IF;
            IF _role_id IS NOT NULL THEN
                INSERT INTO signer.account(role_id,address,status) VALUES(_role_id,_address,'available')
                    ON CONFLICT(address) DO NOTHING;
                _state := 'ready';
            END IF;
        END IF;
    END IF;
    UPDATE signer.local_key SET state=_state,chain_id=_chain_id,player_id=_player_id,permissions=_permissions,
        source_height=_source_height,observed_height=_observed_height,observed_at=NOW()
        WHERE inventory_id=_inventory_id AND address=_address;
    RETURN _state;
END
$function$;

-- This is scheduling state only. Concurrent workers can read the same page,
-- but only one can lock the request and the authorized account. Keep the
-- position per keyring so a busy inventory cannot advance another's scan.
CREATE TABLE signer.claim_cursor (
    inventory_id uuid PRIMARY KEY,
    last_time timestamptz NOT NULL,
    last_id integer NOT NULL,
    prefer_join boolean NOT NULL
);
REVOKE ALL ON signer.claim_cursor FROM PUBLIC,structs_webapp,structs_tsa;
CREATE INDEX signer_tx_pending_proxy_idx ON signer.tx(updated_at,id)
    WHERE contract='v022-1' AND status='pending' AND command='guild-membership-join-proxy';

CREATE FUNCTION signer.claim_transaction_v022(_inventory_id uuid, _allow_paid boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE
    _context RECORD;
    _tx signer.tx%ROWTYPE;
    _account signer.account%ROWTYPE;
    _visited integer[] := '{}';
    _cursor signer.claim_cursor%ROWTYPE;
    _candidate record;
    _page_count integer := 0;
    _page_size integer := 24;
    _next_time timestamptz := '-infinity';
    _next_id integer := 0;
    _prefer_join boolean;
BEGIN
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol<>COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported') THEN RETURN NULL; END IF;
    IF NOT EXISTS (
        SELECT FROM signer.local_key k JOIN signer.account a ON a.address=k.address
        WHERE k.inventory_id=_inventory_id AND k.present AND k.state='ready' AND a.status='available'
          AND k.observed_at>NOW()-INTERVAL '120 seconds'
          AND signer.protocol_at(_context.chain_id,k.source_height)=_context.protocol
          AND signer.protocol_at(_context.chain_id,k.observed_height)=_context.protocol
    ) THEN RETURN NULL; END IF;

    SELECT * INTO _cursor FROM signer.claim_cursor WHERE inventory_id=_inventory_id;
    _prefer_join:=coalesce(_cursor.prefer_join,true);
    -- While signups are waiting, give ordinary work a shorter turn. The
    -- cursor advances even when every candidate on that page is blocked.
    IF NOT _prefer_join AND EXISTS (
        SELECT FROM signer.tx WHERE status='pending' AND contract='v022-1'
          AND chain_id=_context.chain_id AND command='guild-membership-join-proxy'
          AND prepared_height<=_context.indexed_height::bigint
    ) THEN _page_size:=4; END IF;
    -- Page BEFORE checking proofs/permissions. The ordinary queue still covers
    -- every command, including registrations and joins beyond the fast lookups.
    -- Alternate first choice after a join so a stream of signups cannot starve
    -- ordinary work. Managed pool registrations keep their existing priority.
    FOR _candidate IN
        (SELECT 0 AS priority,t.updated_at,t.id FROM signer.account registering
         JOIN signer.account_pool_source pool ON pool.account_id=registering.id
         JOIN signer.tx t ON t.id=registering.registration_tx_id
         WHERE registering.status='pending' AND t.command='address-register'
           AND t.status='pending' AND t.contract='v022-1' AND t.chain_id=_context.chain_id
           AND t.prepared_height<=_context.indexed_height::bigint
         ORDER BY t.updated_at,t.id LIMIT 4)
        UNION ALL
        (SELECT CASE WHEN _prefer_join THEN 1 ELSE 3 END,t.updated_at,t.id FROM signer.tx t
         WHERE t.status='pending' AND t.contract='v022-1' AND t.chain_id=_context.chain_id
           AND t.command='guild-membership-join-proxy' AND t.prepared_height<=_context.indexed_height::bigint
         ORDER BY t.updated_at,t.id LIMIT 4)
        UNION ALL
        (SELECT 2,t.updated_at,t.id FROM signer.tx t
         WHERE t.status='pending' AND t.contract='v022-1' AND t.chain_id=_context.chain_id
           AND t.prepared_height<=_context.indexed_height::bigint
           AND (_allow_paid IS TRUE OR t.command NOT IN ('guild-create','reactor-restart','vault-ibc-transfer'))
           AND (t.updated_at,t.id)>(coalesce(_cursor.last_time,'-infinity'),coalesce(_cursor.last_id,0))
         ORDER BY t.updated_at,t.id LIMIT _page_size)
        ORDER BY 1,2,3
    LOOP
        IF _candidate.priority=2 THEN
            _page_count:=_page_count+1;
            IF _page_count=_page_size THEN
                _next_time:=_candidate.updated_at;
                _next_id:=_candidate.id;
            END IF;
        END IF;
        IF _candidate.id=ANY(_visited) THEN CONTINUE; END IF;
        _visited:=array_append(_visited,_candidate.id);
        -- Lock only the winning pair, never a prefetched page of requests.
        SELECT a.* INTO _account FROM signer.tx t
        JOIN signer.authorized_accounts_v022(_candidate.id) eligible ON TRUE
        JOIN signer.account a ON a.id=eligible.account_id
        JOIN signer.local_key k ON k.address=a.address AND k.inventory_id=_inventory_id
        WHERE t.id=_candidate.id AND t.status='pending' AND t.contract='v022-1'
          AND t.chain_id=_context.chain_id AND t.prepared_height<=_context.indexed_height::bigint
          AND (_allow_paid IS TRUE OR t.command NOT IN ('guild-create','reactor-restart','vault-ibc-transfer'))
          AND a.status='available' AND k.present AND k.state='ready'
          AND k.chain_id=t.chain_id AND k.player_id=t.requested_player_id
          AND k.observed_at>NOW()-INTERVAL '120 seconds'
          AND signer.protocol_at(_context.chain_id,k.source_height)=_context.protocol
          AND signer.protocol_at(_context.chain_id,k.observed_height)=_context.protocol
        ORDER BY a.updated_at,a.id LIMIT 1 FOR UPDATE OF t,a SKIP LOCKED;
        IF NOT FOUND THEN CONTINUE; END IF;
        UPDATE signer.account SET status='signing',updated_at=NOW() WHERE id=_account.id RETURNING * INTO _account;
        UPDATE signer.tx SET status='claimed',account_id=_account.id,claim_token=gen_random_uuid(),
            claim_inventory_id=_inventory_id,updated_at=NOW()
        WHERE id=_candidate.id RETURNING * INTO _tx;
        IF _candidate.priority<2 THEN
            _next_time:=coalesce(_cursor.last_time,'-infinity');
            _next_id:=coalesce(_cursor.last_id,0);
        ELSIF _candidate.priority=2 THEN
            -- Resume after the claimed row, even partway through a page.
            -- The claim changed _tx.updated_at, so keep the original sort key.
            _next_time:=_candidate.updated_at;
            _next_id:=_candidate.id;
        END IF;
        _prefer_join:=_tx.command<>'guild-membership-join-proxy';
        EXIT;
    END LOOP;

    IF (_next_time,_next_id,_prefer_join) IS DISTINCT FROM
       (coalesce(_cursor.last_time,'-infinity'::timestamptz),coalesce(_cursor.last_id,0),coalesce(_cursor.prefer_join,true)) THEN
        INSERT INTO signer.claim_cursor VALUES (_inventory_id,_next_time,_next_id,_prefer_join)
        ON CONFLICT (inventory_id) DO UPDATE SET last_time=excluded.last_time,
            last_id=excluded.last_id,prefer_join=excluded.prefer_join;
    END IF;
    IF _tx.id IS NULL THEN RETURN NULL; END IF;
    RETURN jsonb_build_object('transaction',to_jsonb(_tx),'account',to_jsonb(_account));
END
$function$;

-- Preserve the existing worker entry point while the dual-version TSA rolls out.
CREATE OR REPLACE FUNCTION signer.claim_transaction_v022(_inventory_id uuid)
 RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
    SELECT signer.claim_transaction_v022(_inventory_id,true)
$$;

REVOKE ALL ON FUNCTION signer.claim_transaction_v022(uuid,boolean) FROM PUBLIC,structs_webapp;
GRANT EXECUTE ON FUNCTION signer.claim_transaction_v022(uuid,boolean) TO structs_tsa;

CREATE OR REPLACE FUNCTION signer.request_pool_account_v022(_inventory_id uuid, _role_id integer, _source_account_id integer, _tx_id integer, _permissions numeric, _max_accounts integer, _request_id uuid, _source_context jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _request signer.account_request%ROWTYPE; _source signer.account_pool_source%ROWTYPE;
    _role signer.role%ROWTYPE; _context RECORD; _result JSONB;
BEGIN
    IF _max_accounts IS NULL OR _max_accounts NOT BETWEEN 1 AND 40 THEN
        RAISE EXCEPTION 'automatic role pool limit must be between 1 and 40' USING ERRCODE='22023';
    END IF;
    PERFORM signer.PERMISSION_ARGUMENT(_permissions);
    SELECT * INTO _role FROM signer.role WHERE id=_role_id FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO _request FROM signer.account_request WHERE request_id=_request_id;
    IF FOUND THEN
        SELECT * INTO _source FROM signer.account_pool_source WHERE account_id=_request.account_id;
        IF NOT FOUND OR (_request.role_id,_request.permissions,_request.max_accounts,_request.source,
            _source.source_account_id,_source.queued_tx_id,_source.source_context) IS DISTINCT FROM
            (_role_id,_permissions,_max_accounts,'queue',_source_account_id,_tx_id,_source_context) THEN
            RAISE EXCEPTION 'pool retry differs from its original explicit grant and source' USING ERRCODE='55000';
        END IF;
        RETURN signer.ACCOUNT_REQUEST_V022(_request.account_id);
    END IF;
    -- SQL IDs may be reused after a complete database rebuild. A durable
    -- request may only continue against its original player, key and queue row.
    IF _source_context IS NULL OR NOT EXISTS (SELECT 1 FROM signer.tx t
        JOIN signer.account a ON a.id=_source_account_id AND a.role_id=_role_id
        WHERE t.id=_tx_id AND _role.player_id=t.requested_player_id
          AND _source_context=jsonb_build_object('chain_id',t.chain_id,'player_id',t.requested_player_id,
              'address',a.address,'created_at',extract(epoch FROM t.created_at)::text)) THEN RETURN NULL; END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol IS DISTINCT FROM COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported')
        OR _role.status IS DISTINCT FROM 'ready'::structs.signer_role_status THEN RETURN NULL; END IF;
    -- Count all pool states. Only one new registration per role may be in
    -- flight; registrations themselves have a shared player throttle.
    IF EXISTS (SELECT 1 FROM signer.account_request q JOIN signer.account a ON a.id=q.account_id
        WHERE q.role_id=_role_id AND a.status IN ('stub','generating','pending')) THEN RETURN NULL; END IF;
    -- Copy one actual eligible signing key's exact current grant. Never OR
    -- together role grants or guess new permissions from a queue's combined mask.
    IF NOT EXISTS (SELECT 1 FROM signer.tx t
        JOIN signer.AUTHORIZED_ACCOUNTS_V022(_tx_id) eligible ON eligible.account_id=_source_account_id
        JOIN signer.account a ON a.id=eligible.account_id AND a.role_id=_role_id AND a.status='signing'
        JOIN signer.local_key k ON k.address=a.address AND k.inventory_id=_inventory_id
            AND k.present AND k.state='ready' AND k.observed_at>NOW()-INTERVAL '120 seconds'
                AND signer.protocol_at(_context.chain_id,k.source_height)=_context.protocol
                AND signer.protocol_at(_context.chain_id,k.observed_height)=_context.protocol
        JOIN structs.permission p ON p.id='8-' || a.address || '@0' AND p.val=_permissions
        WHERE t.id=_tx_id AND t.status='pending' AND t.contract='v022-1' AND t.requested_player_id=_role.player_id
          AND signer.PERMISSION_CHECK(a.address,_role.player_id,_permissions::integer))
        OR EXISTS (SELECT 1 FROM signer.AUTHORIZED_ACCOUNTS_V022(_tx_id) a
            JOIN signer.local_key k ON k.address=a.address AND k.inventory_id=_inventory_id
            WHERE a.status='available' AND k.present AND k.state='ready'
                AND k.observed_at>NOW()-INTERVAL '120 seconds'
                AND signer.protocol_at(_context.chain_id,k.source_height)=_context.protocol
                AND signer.protocol_at(_context.chain_id,k.observed_height)=_context.protocol) THEN RETURN NULL; END IF;
    _result := signer.REQUEST_ACCOUNT_V022(_role_id,_permissions,_max_accounts,_request_id,'queue');
    IF _result IS NOT NULL THEN
        INSERT INTO signer.account_pool_source(account_id,source_account_id,queued_tx_id,source_height,source_context)
        VALUES((_result->>'id')::integer,_source_account_id,_tx_id,_context.indexed_height::bigint,_source_context);
    END IF;
    RETURN _result;
END
$function$;

CREATE OR REPLACE FUNCTION signer.prepare_role_key_v022(_role_id integer, _primary_permissions integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _role signer.role%ROWTYPE; _pending structs.player_internal_pending%ROWTYPE;
    _account signer.account%ROWTYPE; _context RECORD;
BEGIN
    IF _primary_permissions IS DISTINCT FROM 33554431 THEN
        RAISE EXCEPTION 'a new player primary key has the protocol-required full grant' USING ERRCODE='22023'; END IF;
    SELECT * INTO _role FROM signer.role WHERE id=_role_id FOR UPDATE;
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF EXISTS (SELECT 1 FROM signer.role_key_request WHERE role_id=_role_id) THEN
        RETURN signer.ROLE_KEY_REQUEST_V022(_role_id); END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol IS DISTINCT FROM COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported')
        OR _role.player_id IS NOT NULL THEN RETURN NULL; END IF;
    SELECT * INTO _pending FROM structs.player_internal_pending WHERE role_id=_role_id;
    IF NOT FOUND OR _pending.guild_id IS DISTINCT FROM _role.guild_id THEN RETURN NULL; END IF;
    IF (SELECT count(*) FROM signer.account WHERE role_id=_role_id)>1 THEN
        RAISE EXCEPTION 'role bootstrap has ambiguous existing accounts' USING ERRCODE='55000'; END IF;
    SELECT * INTO _account FROM signer.account WHERE role_id=_role_id;
    IF FOUND AND (_account.address IS NULL OR _account.status IS DISTINCT FROM 'pending'::structs.signer_account_status
        OR _account.registration_tx_id IS NOT NULL) THEN
        RAISE EXCEPTION 'existing role key cannot be replaced during bootstrap' USING ERRCODE='55000'; END IF;
    INSERT INTO signer.role_key_request(role_id,guild_id,username,permissions,address,account_id,external_requested)
    VALUES(_role_id,_role.guild_id,_pending.username,_primary_permissions,_account.address,_account.id,
        EXISTS(SELECT 1 FROM structs.player_external_pending WHERE primary_address=_account.address));
    IF _role.status='stub' THEN UPDATE signer.role SET status='generating',updated_at=NOW() WHERE id=_role_id; END IF;
    RETURN signer.ROLE_KEY_REQUEST_V022(_role_id);
END
$function$;

CREATE OR REPLACE FUNCTION signer.bind_role_key_v022(_role_id integer, _request_id uuid, _address character varying, _pubkey character varying, _signature character varying)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _q signer.role_key_request%ROWTYPE; _context RECORD; _tx JSONB; _actor VARCHAR; _id INTEGER;
BEGIN
    SELECT * INTO _q FROM signer.role_key_request WHERE role_id=_role_id FOR UPDATE;
    IF NOT FOUND OR _q.request_id IS DISTINCT FROM _request_id OR _q.activated
        OR (_q.address IS NOT NULL AND _q.address IS DISTINCT FROM _address)
        OR _address IS NULL OR _address !~ '^structs1[ac-hj-np-z02-9]{38}$'
        OR _pubkey IS NULL OR _pubkey !~ '^(02|03)[0-9a-f]{64}$'
        OR _signature IS NULL OR _signature !~ '^[0-9a-f]{128}$' THEN
        RAISE EXCEPTION 'role key identity or proof does not match its request' USING ERRCODE='55000'; END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol IS DISTINCT FROM COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported')
        OR EXISTS (SELECT 1 FROM structs.player_address WHERE address=_address AND status='approved') THEN
        RETURN signer.ROLE_KEY_REQUEST_V022(_role_id); END IF;
    UPDATE structs.player_internal_pending SET primary_address=_address
        WHERE role_id=_role_id AND (primary_address IS NULL OR primary_address=_address);
    IF NOT FOUND THEN RAISE EXCEPTION 'pending role identity is missing or changed' USING ERRCODE='55000'; END IF;
    IF _q.account_id IS NULL THEN
        INSERT INTO signer.account(role_id,address,status) VALUES(_role_id,_address,'pending') RETURNING id INTO _id;
        UPDATE signer.role_key_request SET address=_address,account_id=_id WHERE role_id=_role_id;
    END IF;
    IF _q.external_requested THEN RETURN signer.ROLE_KEY_REQUEST_V022(_role_id); END IF;
    IF _q.proxy_tx_id IS NOT NULL THEN
        IF NOT signer.REGISTRATION_FAILED_V022(_q.proxy_tx_id)
            OR _context.indexed_height::bigint<=(SELECT source_height FROM signer.tx_proxy_proof WHERE tx_id=_q.proxy_tx_id) THEN
            RETURN signer.ROLE_KEY_REQUEST_V022(_role_id); END IF;
    END IF;
    SELECT r.player_id INTO _actor FROM signer.role r JOIN structs.player p ON p.id=r.player_id
    WHERE r.status='ready' AND p.guild_id=_q.guild_id AND EXISTS (SELECT 1 FROM signer.account a
        WHERE a.role_id=r.id AND a.status IN ('available','signing') AND signer.PERMISSION_CHECK(a.address,_q.guild_id,512))
        ORDER BY r.id LIMIT 1;
    IF FOUND THEN
        _tx := signer.CREATE_PROXY_TRANSACTION_V022(_actor,_q.guild_id,_address,_pubkey,_signature,'{}');
        INSERT INTO signer.role_proxy_attempt(tx_id,role_id) VALUES((_tx->>'id')::integer,_role_id);
        UPDATE signer.role_key_request SET proxy_tx_id=(_tx->>'id')::integer WHERE role_id=_role_id;
    ELSE
        -- Preserve the existing first-role path: a guild member signs this
        -- public proof through the webapp. Never also queue an internal send.
        INSERT INTO structs.player_external_pending(guild_id,primary_address,pubkey,signature)
        VALUES(_q.guild_id,_address,_pubkey,_signature)
        ON CONFLICT(primary_address) DO NOTHING;
        IF NOT EXISTS (SELECT 1 FROM structs.player_external_pending WHERE primary_address=_address
            AND guild_id=_q.guild_id AND pubkey=_pubkey AND signature=_signature) THEN
            RAISE EXCEPTION 'existing external role proof differs from this request' USING ERRCODE='55000'; END IF;
        UPDATE signer.role_key_request SET external_requested=TRUE WHERE role_id=_role_id;
    END IF;
    UPDATE signer.role SET status='pending',updated_at=NOW() WHERE id=_role_id;
    RETURN signer.ROLE_KEY_REQUEST_V022(_role_id);
END
$function$;

CREATE OR REPLACE FUNCTION signer.activate_role_key_v022(_role_id integer, _request_id uuid, _player_id character varying, _source_height bigint, _observed_height bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _q signer.role_key_request%ROWTYPE; _context RECORD;
BEGIN
    SELECT * INTO _q FROM signer.role_key_request WHERE role_id=_role_id FOR UPDATE;
    IF NOT FOUND OR _q.request_id IS DISTINCT FROM _request_id OR _q.address IS NULL OR _player_id IS NULL
        OR _source_height IS NULL OR _observed_height IS NULL
        OR _observed_height NOT BETWEEN _source_height AND _source_height+5 THEN RETURN FALSE; END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol IS DISTINCT FROM COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported')
        OR _context.indexed_height::bigint<>_source_height
        OR signer.protocol_at(_context.chain_id,_observed_height) IS DISTINCT FROM _context.protocol
        OR NOT EXISTS (SELECT 1 FROM signer.role r JOIN structs.player p ON p.id=r.player_id
            JOIN structs.player_address pa ON pa.address=_q.address AND pa.player_id=p.id AND pa.status='approved'
            JOIN structs.permission mask ON mask.id='8-' || pa.address || '@0' AND mask.val=_q.permissions
            WHERE r.id=_role_id AND r.status='ready' AND p.id=_player_id
                AND p.primary_address=_q.address AND p.guild_id=_q.guild_id)
        OR (_q.proxy_tx_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM signer.tx_submission s
            WHERE s.tx_id=_q.proxy_tx_id AND s.state='committed' AND s.deliver_tx->>'code'='0'
                AND (s.deliver_tx->>'height')::bigint<=_source_height)) THEN RETURN FALSE; END IF;
    UPDATE signer.account SET status='available',updated_at=NOW()
        WHERE id=_q.account_id AND role_id=_role_id AND address=_q.address AND status='pending' AND registration_tx_id IS NULL;
    IF FOUND THEN UPDATE signer.role_key_request SET activated=TRUE WHERE role_id=_role_id; RETURN TRUE; END IF;
    RETURN _q.activated;
END
$function$;

CREATE OR REPLACE FUNCTION signer.request_role_v022(_name character varying, _guild_id character varying, _permissions integer, _request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _saved signer.role_operator_request%ROWTYPE; _role_id INTEGER; _context RECORD;
BEGIN
    IF _name IS NULL OR length(_name) NOT BETWEEN 1 AND 128 OR _guild_id IS NULL
        OR _guild_id !~ '^0-[1-9][0-9]*$' OR _permissions IS DISTINCT FROM 33554431 OR _request_id IS NULL THEN
        RAISE EXCEPTION 'manual role request requires a name, guild, request UUID and full primary grant' USING ERRCODE='22023'; END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('tsa-role-request:' || _request_id::text,0));
    SELECT * INTO _saved FROM signer.role_operator_request WHERE request_id=_request_id;
    IF FOUND THEN
        IF (_saved.username,_saved.guild_id,_saved.permissions) IS DISTINCT FROM (_name,_guild_id,_permissions) THEN
            RAISE EXCEPTION 'role request UUID identifies a different request' USING ERRCODE='55000'; END IF;
        RETURN signer.ROLE_KEY_REQUEST_V022(_saved.role_id);
    END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _context.transaction_ready IS DISTINCT FROM TRUE OR _context.protocol IS DISTINCT FROM COALESCE(signer.protocol_at(_context.chain_id,_context.indexed_height::numeric),'unsupported')
        OR NOT EXISTS (SELECT 1 FROM structs.guild WHERE id=_guild_id) THEN
        RAISE EXCEPTION 'guild index is not ready for a new role' USING ERRCODE='55000'; END IF;
    INSERT INTO structs.player_internal_pending(username,guild_id) VALUES(_name,_guild_id) RETURNING role_id INTO _role_id;
    INSERT INTO signer.role_operator_request(request_id,role_id,username,guild_id,permissions)
    VALUES(_request_id,_role_id,_name,_guild_id,_permissions);
    RETURN signer.PREPARE_ROLE_KEY_V022(_role_id,_permissions);
END
$function$;

CREATE OR REPLACE FUNCTION signer.save_signed_transaction_v022(_tx_id integer, _claim_token uuid, _signed_bytes bytea, _account_number numeric, _sequence numeric, _source_height numeric, _timeout_height numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _tx signer.tx%ROWTYPE; _account signer.account%ROWTYPE; _saved signer.tx_submission%ROWTYPE; _context RECORD;
BEGIN
    PERFORM signer.UINT64_ARGUMENT(_account_number,'account number');
    PERFORM signer.UINT64_ARGUMENT(_sequence,'sequence');
    PERFORM signer.UINT64_ARGUMENT(_source_height,'source height',FALSE);
    PERFORM signer.UINT64_ARGUMENT(_timeout_height,'timeout height');
    IF _source_height NOT BETWEEN 3353000 AND 9007199254740991
        OR (_timeout_height<>0 AND _timeout_height NOT BETWEEN _source_height+1 AND 9007199254740991)
        OR _signed_bytes IS NULL OR octet_length(_signed_bytes) NOT BETWEEN 1 AND 1048576 THEN
        RAISE EXCEPTION 'invalid signed submission context or byte size' USING ERRCODE='22023';
    END IF;
    SELECT * INTO _tx FROM signer.tx WHERE id=_tx_id FOR UPDATE;
    IF NOT FOUND OR _tx.contract IS DISTINCT FROM 'v022-1' OR _tx.claim_token IS DISTINCT FROM _claim_token
        OR _claim_token IS NULL THEN
        RAISE EXCEPTION 'invalid submission claim' USING ERRCODE='55000';
    END IF;
    SELECT * INTO _saved FROM signer.tx_submission WHERE tx_id=_tx_id;
    IF FOUND THEN
        IF _saved.signed_bytes IS DISTINCT FROM _signed_bytes OR _saved.account_number<>_account_number
            OR _saved.sequence<>_sequence OR _saved.source_height<>_source_height OR _saved.timeout_height<>_timeout_height THEN
            RAISE EXCEPTION 'request already has a different signed identity' USING ERRCODE='55000';
        END IF;
        RETURN signer.SUBMISSION_V022(_tx_id);
    END IF;
    SELECT * INTO _account FROM signer.account WHERE id=_tx.account_id FOR UPDATE;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _tx.status<>'claimed' OR _account.status IS DISTINCT FROM 'signing'::structs.signer_account_status
        OR _context.transaction_ready IS DISTINCT FROM TRUE OR _context.chain_id IS DISTINCT FROM _tx.chain_id
        OR signer.protocol_at(_tx.chain_id,_source_height) IS DISTINCT FROM _context.protocol
        OR signer.v024_claim_key_ready(_tx,_context.protocol) IS NOT TRUE
        OR _source_height>_context.indexed_height::bigint+5
        OR _source_height<_tx.prepared_height OR _source_height<_context.indexed_height::bigint-5
        OR EXISTS (SELECT 1 FROM signer.tx_registration_proof WHERE tx_id=_tx_id AND source_height>_source_height)
        OR NOT EXISTS (SELECT 1 FROM signer.AUTHORIZED_ACCOUNTS_V022(_tx_id) WHERE account_id=_account.id) THEN
        RAISE EXCEPTION 'claim is no longer ready or authorized for signing' USING ERRCODE='55000';
    END IF;
    INSERT INTO signer.tx_submission(tx_id,claim_token,account_id,address,chain_id,signed_bytes,
        account_number,sequence,source_height,timeout_height,request)
    VALUES(_tx_id,_claim_token,_account.id,_account.address,_tx.chain_id,_signed_bytes,
        _account_number,_sequence,_source_height,_timeout_height,
        jsonb_build_object('transaction',to_jsonb(_tx),'authority',(SELECT jsonb_agg(to_jsonb(a) ORDER BY check_type,object_id,permission)
            FROM signer.tx_authority a WHERE tx_id=_tx_id),'registration_proof',signer.REGISTRATION_PROOF_V022(_tx_id)));
    RETURN signer.SUBMISSION_V022(_tx_id);
END
$function$;

CREATE OR REPLACE FUNCTION signer.begin_submission_v022(_tx_id integer, _claim_token uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
AS $function$
DECLARE _tx signer.tx%ROWTYPE; _saved signer.tx_submission%ROWTYPE; _context RECORD;
BEGIN
    SELECT * INTO _tx FROM signer.tx WHERE id=_tx_id FOR UPDATE;
    SELECT * INTO _saved FROM signer.tx_submission WHERE tx_id=_tx_id FOR UPDATE;
    IF NOT FOUND OR _claim_token IS NULL OR _saved.claim_token IS DISTINCT FROM _claim_token THEN
        RAISE EXCEPTION 'invalid submission claim' USING ERRCODE='55000';
    END IF;
    IF _saved.state<>'prepared' THEN RETURN FALSE; END IF;
    SELECT * INTO _context FROM structs.api_readiness(ARRAY[]::TEXT[]);
    IF _tx.status<>'claimed' OR _context.transaction_ready IS DISTINCT FROM TRUE
        OR _context.chain_id IS DISTINCT FROM _saved.chain_id
        OR signer.protocol_at(_saved.chain_id,_saved.source_height) IS DISTINCT FROM _context.protocol
        OR signer.v024_claim_key_ready(_tx,_context.protocol) IS NOT TRUE
        OR (_saved.timeout_height<>0 AND _context.indexed_height::bigint>=_saved.timeout_height)
        OR NOT EXISTS (SELECT 1 FROM signer.AUTHORIZED_ACCOUNTS_V022(_tx_id) WHERE account_id=_saved.account_id AND status='signing') THEN
        RAISE EXCEPTION 'submission is no longer ready or authorized' USING ERRCODE='55000';
    END IF;
    UPDATE signer.tx_submission SET state='sending',send_started_at=NOW(),updated_at=NOW() WHERE tx_id=_tx_id;
    UPDATE signer.tx SET status='broadcast',updated_at=NOW() WHERE id=_tx_id;
    RETURN TRUE;
END
$function$;

COMMIT;
