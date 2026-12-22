-- Deploy structs-pg:v024-signer-depot to pg
BEGIN;
SET LOCAL lock_timeout='5s';

CREATE OR REPLACE FUNCTION signer.PERMISSION_OBJECT_OWNER(_object_id CHARACTER VARYING)
RETURNS CHARACTER VARYING AS
$BODY$
DECLARE
    _owner CHARACTER VARYING;
BEGIN
    CASE split_part(_object_id, '-', 1)
        WHEN '0' THEN SELECT owner INTO _owner FROM structs.guild WHERE id=_object_id;
        WHEN '1' THEN SELECT id INTO _owner FROM structs.player WHERE id=_object_id;
        WHEN '2' THEN SELECT owner INTO _owner FROM structs.planet WHERE id=_object_id;
        WHEN '3' THEN SELECT owner INTO _owner FROM structs.reactor WHERE id=_object_id;
        WHEN '4' THEN SELECT owner INTO _owner FROM structs.substation WHERE id=_object_id;
        WHEN '5' THEN SELECT owner INTO _owner FROM structs.struct WHERE id=_object_id AND NOT is_destroyed;
        WHEN '6' THEN SELECT controller INTO _owner FROM structs.allocation WHERE id=_object_id;
        WHEN '9' THEN SELECT owner INTO _owner FROM structs.fleet WHERE id=_object_id;
        WHEN '10' THEN SELECT owner INTO _owner FROM structs.provider WHERE id=_object_id;
        WHEN '11' THEN SELECT owner INTO _owner FROM structs.agreement WHERE id=_object_id;
        WHEN '12' THEN
            IF signer.v024_active() THEN
                SELECT d.guild_id INTO _owner FROM structs.fleet_depot d
                    JOIN structs.guild g ON g.id=d.guild_id WHERE d.id=_object_id;
            END IF;
        ELSE RETURN NULL;
    END CASE;
    RETURN NULLIF(_owner, '');
END
$BODY$
LANGUAGE plpgsql STABLE;

CREATE OR REPLACE FUNCTION signer.PERMISSION_CHECK(
    _address CHARACTER VARYING,
    _object_id CHARACTER VARYING,
    _permission INTEGER
) RETURNS BOOLEAN AS
$BODY$
DECLARE
    _player_id CHARACTER VARYING;
    _guild_id CHARACTER VARYING;
    _guild_rank NUMERIC;
    _key_permission INTEGER;
    _owner CHARACTER VARYING;
BEGIN
    IF _permission IS NULL OR _permission < 1 OR _permission > 33554431 THEN
        RETURN FALSE;
    END IF;

    -- Ownership still resolves 5-N for object-owner gameplay checks.
    -- Only the use of a direct or rank grant on the hull itself is retired.
    IF _object_id LIKE '5-%' AND signer.v024_active() THEN RETURN FALSE; END IF;
    IF _object_id LIKE '12-%' AND (_permission & ~1042)<>0 THEN RETURN FALSE; END IF;

    -- Association is resolved live; permission.player_id is insert-time metadata.
    -- A vault is an economic account and must never become a signing identity.
    SELECT p.id,p.guild_id,p.guild_rank,permission.val
      INTO _player_id,_guild_id,_guild_rank,_key_permission
      FROM structs.player_address pa
      JOIN structs.player p ON p.id=pa.player_id
      JOIN structs.permission permission ON permission.id='8-' || pa.address || '@0'
     WHERE pa.address=_address AND pa.status='approved'
       AND NOT EXISTS (SELECT 1 FROM structs.vault v WHERE v.address=pa.address);
    IF _player_id IS NULL OR _key_permission IS NULL
        OR (_key_permission & _permission) <> _permission THEN
        RETURN FALSE;
    END IF;

    _owner := signer.PERMISSION_OBJECT_OWNER(_object_id);
    IF _owner IS NULL THEN RETURN FALSE; END IF;
    IF _owner = _player_id THEN RETURN TRUE; END IF;
    IF EXISTS (SELECT 1 FROM structs.guild WHERE id=_owner AND owner=_player_id) THEN
        RETURN TRUE;
    END IF;
    IF EXISTS (SELECT 1 FROM structs.permission
        WHERE id=_object_id || '@' || _player_id AND (val & _permission)=_permission) THEN
        RETURN TRUE;
    END IF;

    IF _object_id LIKE '12-%' AND (_guild_id IS DISTINCT FROM _owner OR _guild_rank=0) THEN
        RETURN FALSE;
    END IF;
    -- Rank never grants administration. All bits must be present in the same
    -- rank register; don't combine incomplete direct grants with rank grants.
    IF (_permission & 2) <> 0 OR _guild_rank IS NULL
        OR NOT EXISTS (SELECT 1 FROM structs.guild WHERE id=_guild_id) THEN
        RETURN FALSE;
    END IF;
    RETURN NOT EXISTS (
        SELECT 1 FROM generate_series(0,24) AS bits(bit)
        LEFT JOIN structs.permission_guild_rank r
          ON r.object_id=_object_id AND r.guild_id=_guild_id AND r.permission=(1::bigint << bits.bit)
        WHERE (_permission & (1 << bits.bit)) <> 0
          AND (r.rank IS NULL OR r.rank=0 OR r.rank < _guild_rank)
    );
END
$BODY$
LANGUAGE plpgsql STABLE;

CREATE FUNCTION signer.v024_depot_uint(_n text, _zero boolean DEFAULT false)
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN _n ~ '^(0|[1-9][0-9]{0,19})$'
        THEN _n::numeric<=18446744073709551615 AND (_zero OR _n<>'0') ELSE false END;
$$;

-- FromOwnerId can name a prefunded vault with no reverse index yet. Derive
-- exactly authtypes.NewModuleAddress("structs/vault/" + canonical owner ID)
-- and encode its 20 bytes with the chain's Bech32 prefix.
CREATE FUNCTION signer.v024_vault_source(_owner varchar) RETURNS varchar
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path=pg_catalog,pg_temp AS $$
DECLARE
    data bytea;
    alphabet constant text := 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';
    generators constant int[] := ARRAY[996825010,642813549,513874426,1027748829,705979059];
    words int[] := ARRAY[3,3,3,3,3,3,3,0,19,20,18,21,3,20,19]; -- expanded HRP
    checksum int := 1;
    topbits int;
    word int;
    result text := 'structs1';
BEGIN
    IF _owner !~ '^[01]-[1-9][0-9]{0,19}$' THEN RETURN NULL; END IF;
    IF substr(_owner,3)::numeric > 18446744073709551615 THEN RETURN NULL; END IF;
    data := sha256(convert_to('structs/vault/' || _owner, 'UTF8'));
    FOR i IN 0..31 LOOP
        word := ((get_byte(data,i*5/8)*256 + get_byte(data,i*5/8+1)) >> (11-i*5%8)) & 31;
        words := array_append(words,word);
        result := result || substr(alphabet,word+1,1);
    END LOOP;
    FOREACH word IN ARRAY (words || ARRAY[0,0,0,0,0,0]) LOOP
        topbits := checksum >> 25;
        checksum := ((checksum & 33554431) << 5) # word;
        FOR bit IN 0..4 LOOP
            IF (topbits & (1 << bit)) <> 0 THEN checksum := checksum # generators[bit+1]; END IF;
        END LOOP;
    END LOOP;
    checksum := checksum # 1;
    FOR i IN REVERSE 5..0 LOOP
        result := result || substr(alphabet,((checksum >> (5*i)) & 31)+1,1);
    END LOOP;
    RETURN result;
END $$;

-- An ordinary vault can hold funds before its first use registers the
-- reverse index. Never infer restricted custody or borrow another identity.
CREATE FUNCTION signer.v024_vault_funded(_id text, _denom text, _amount numeric)
RETURNS boolean LANGUAGE plpgsql STABLE AS $$
DECLARE source_address varchar;
BEGIN
    SELECT address INTO source_address FROM structs.vault WHERE owner_id=_id;
    IF NOT FOUND THEN
        source_address := signer.v024_vault_source(_id);
        IF source_address IS NULL OR signer.permission_object_owner(_id) IS NULL
           OR EXISTS (SELECT FROM structs.vault WHERE address=source_address)
        THEN RETURN FALSE; END IF;
    END IF;
    RETURN NOT EXISTS (SELECT FROM structs.player_address WHERE address=source_address AND status='approved')
       AND EXISTS (SELECT FROM structs.api_inventory
                   WHERE owner_type='address' AND owner_id=source_address
                     AND denom=_denom AND balance>=_amount);
END $$;

-- Packet timeouts are absolute counterparty values, independent of the
-- enclosing transaction timeout. Only traced vouchers are routed in v0.24.
CREATE FUNCTION signer.v024_vault_check(p_tx signer.tx,p_address varchar)
RETURNS boolean LANGUAGE plpgsql STABLE AS $$
DECLARE
    args jsonb:=p_tx.args; flags jsonb:=p_tx.flags;
    payer text:=args->>0; recipient text:=args->>1;
    authority text:=payer;
    coin text[]; depot structs.fleet_depot%ROWTYPE;
    h text:=coalesce(flags->>'packet-timeout-height','0');
    revision text:=coalesce(flags->>'packet-timeout-revision','0');
    ts text:=coalesce(flags->>'packet-timeout-timestamp','0');
BEGIN
    coin:=regexp_match(args->>-1,'^([1-9][0-9]{0,77})([a-zA-Z][a-zA-Z0-9/:._-]{2,127})$');
    IF coin IS NULL OR coin[1]::numeric>115792089237316195423570985008687907853269984665640564039457584007913129639935
        OR NOT signer.v024_vault_funded(payer,coin[2],coin[1]::numeric) THEN RETURN FALSE; END IF;
    IF p_tx.command='vault-send' THEN
        IF jsonb_array_length(args)<>3 OR flags<>'{}'::jsonb OR recipient=payer THEN RETURN FALSE; END IF;
        IF payer LIKE '12-%' OR recipient LIKE '12-%' THEN
            SELECT * INTO depot FROM structs.fleet_depot d WHERE d.id=CASE WHEN payer LIKE '12-%' THEN payer ELSE recipient END;
            IF NOT FOUND THEN RETURN FALSE; END IF;
            authority:=depot.guild_id;
            IF payer=depot.id THEN
                IF recipient<>depot.guild_id THEN RETURN FALSE; END IF;
            ELSE
                -- A guild may fund its own depot in another guild's token
                -- for imports. Withdrawals to the parent can recover any coin.
                IF payer<>depot.guild_id OR NOT EXISTS (SELECT FROM structs.guild WHERE 'uguild.'||id=coin[2])
                    THEN RETURN FALSE; END IF;
            END IF;
        ELSIF recipient !~ '^[01]-[1-9][0-9]*$' OR signer.permission_object_owner(recipient) IS NULL THEN
            RETURN FALSE;
        END IF;
    ELSIF p_tx.command='vault-ibc-transfer' THEN
        IF jsonb_array_length(args)<>4
            OR flags-ARRAY['packet-timeout-height','packet-timeout-revision','packet-timeout-timestamp','packet-memo']<>'{}'::jsonb
            OR NOT signer.v024_depot_uint(h,true) OR NOT signer.v024_depot_uint(revision,true)
            OR NOT signer.v024_depot_uint(ts,true) OR (h='0' AND (revision<>'0' OR ts='0'))
            OR (ts<>'0' AND NOT EXISTS(SELECT FROM structs.production_clock
                WHERE ts::numeric>extract(epoch FROM block_time)*1000000000+submicrosecond_nanos))
            OR octet_length(coalesce(flags->>'packet-memo',''))>32768
            OR recipient !~ '^channel-(0|[1-9][0-9]{0,19})$'
            OR NOT signer.v024_depot_uint(substr(recipient,9),true)
            OR octet_length(args->>2) NOT BETWEEN 1 AND 2048
            OR (args->>2) ~ '(^-|[[:space:][:cntrl:]])'
            OR coin[2] !~ '^ibc/[A-F0-9]{64}$'
            OR coin[1]::numeric=115792089237316195423570985008687907853269984665640564039457584007913129639935
            THEN RETURN FALSE; END IF;
    ELSE RETURN FALSE; END IF;
    RETURN authority ~ '^[01]-[1-9][0-9]*$' AND signer.permission_object_owner(authority) IS NOT NULL
        AND (p_address IS NULL OR signer.permission_check(p_address,authority,16) IS TRUE);
END $$;

-- At execution the reference must precede the transaction, be no older
-- than 3,600 blocks and already include the hull. Both sources of new
-- tradeable IDs are retained after build completion or position changes.
CREATE FUNCTION signer.v024_sell_header(_hull text, _ref bigint)
RETURNS bytea LANGUAGE sql STABLE AS $$
    SELECT decode(b.block_hash,'hex')
      FROM structs.production_clock c JOIN sync_state.block_log b ON b.chain_id=c.chain_id
     WHERE b.height=_ref AND b.height>=4796000 AND b.height BETWEEN c.height-3599 AND c.height
       AND b.block_hash ~ '^[0-9a-fA-F]{64}$'
       AND NOT EXISTS (SELECT FROM structs.struct_lifecycle l WHERE l.chain_id=b.chain_id
                       AND l.struct_id=_hull AND l.action='shipIn' AND l.block_height>b.height)
       AND NOT EXISTS (SELECT FROM sync_state.v024_event e WHERE e.chain_id=b.chain_id
                       AND e.event_type='structs.structs.EventWork' AND e.payload->>'action'='opened'
                       AND e.payload#>>'{job,category}'='build'
                       AND e.payload#>>'{job,objectId}'=_hull AND e.block_height>b.height);
$$;

-- A NULL public fill is possible for an adopted base or vesting account.
-- Check the bank balance as an upper bound in that case. TSA must still
-- simulate against the current chain before transport to prove spendability.
CREATE FUNCTION signer.v024_sale_available(d view.fleet_depot, l view.fleet_depot_listing, minimum_total numeric)
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
    SELECT coalesce(d.id=l.depot_id AND d.substation_id IS NOT NULL
           AND l.bid>=minimum_total AND minimum_total>0
           AND l.stock<l.maximum AND d.supply-d.draw>=l.unit_draw
           AND coalesce(d.spendable,d.balance)>=l.bid, false);
$$;

CREATE FUNCTION signer.v024_sell_receipt(_actor text, _hull text, _kind int,
    _ref text, _proof text, _nonce text)
RETURNS boolean LANGUAGE plpgsql STABLE AS $$
DECLARE
    header bytea; challenge bytea; digest bytea;
    work numeric:=CASE WHEN _kind IN (3,5,9) THEN 600000000
        WHEN _kind IN (4,6,7,8,10,13) THEN 1200000000
        WHEN _kind IN (2,11,12) THEN 2400000000 END;
BEGIN
    IF work IS NULL OR signer.v024_proof_shape(_proof,_nonce) IS NOT TRUE
        OR NOT signer.v024_depot_uint(_ref) THEN RETURN FALSE; END IF;
    IF _ref::numeric>9223372036854775807 THEN RETURN FALSE; END IF;
    header:=signer.v024_sell_header(_hull,_ref::bigint);
    IF header IS NULL THEN RETURN FALSE; END IF;
    challenge:=sha256(convert_to('structs/fleet-depot-sell/v1','UTF8')||
        structs.work_string('structstestnet-111')||structs.work_string(_actor)||structs.work_string(_hull)||
        structs.work_uint64(_kind)||structs.work_uint64(_ref::numeric)||structs.work_uint64(work)||header);
    digest:=sha256(challenge||structs.work_uint64(_nonce::numeric));
    RETURN encode(digest,'hex')=_proof AND substring(digest,1,8)<=structs.work_uint64(div(18446744073709551615,work));
END $$;

-- Read home, queue, slot, power and ship state at each check. Trade readiness
-- cannot be inferred from ownership alone. A sale needs no Command Ship.
-- Reject an impossible load here. A candidate dependent on primary power
-- still requires TSA's live simulation, including the new hull's draw.
CREATE FUNCTION signer.v024_ship_check(_actor text, _kind int, _ambit text, _slot int, _hull text)
RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT FROM view.player_power_v024 p
        JOIN structs.planet home ON home.id=p.planet_id AND home.owner=p.player_id
        JOIN structs.fleet f ON f.id=p.fleet_id AND f.owner=p.player_id
        JOIN structs.struct_type t ON t.id=_kind AND t.category='fleet' AND t.max_health>0
        LEFT JOIN structs.struct_attribute quantity ON quantity.id='6-'||p.player_id||'-'||_kind
        WHERE p.player_id=_actor AND p.online IS DISTINCT FROM FALSE
          AND f.location_id=home.id AND f.location_type='planet' AND f.status='onStation'
          AND home.status='active' AND coalesce(home.location_list_start,'')=''
          AND coalesce(home.location_list_end,'')='' AND home.location_list_count=0
          AND (t.possible_ambit & CASE _ambit WHEN 'water' THEN 2 WHEN 'land' THEN 4
                     WHEN 'air' THEN 8 WHEN 'space' THEN 16 ELSE 0 END)<>0
          AND _slot>=0 AND _slot<CASE _ambit WHEN 'water' THEN f.water_slots WHEN 'land' THEN f.land_slots
                     WHEN 'air' THEN f.air_slots WHEN 'space' THEN f.space_slots END
          AND f.map->_ambit->>_slot=coalesce(_hull,'')
          AND CASE WHEN _hull IS NULL THEN
            p.capacity_limit_p-p.total_load_p>=t.passive_draw_p
            AND coalesce(quantity.val,0)<18446744073709551615
            AND (t.build_limit=0 OR t.build_limit>coalesce(quantity.val,0))
            AND EXISTS (SELECT FROM structs.struct cmd JOIN view.struct_status s ON s.struct_id=cmd.id
                WHERE cmd.id=f.command_struct AND cmd.owner=_actor AND cmd.type=1
                  AND cmd.location_type='fleet' AND cmd.location_id=f.id AND NOT cmd.is_destroyed
                  AND s.built AND s.online)
          ELSE quantity.val>0 AND p.structs_load_p>=t.passive_draw_p
            AND (SELECT count(*) FROM structs.struct_defender WHERE protected_struct_id=_hull)<=64
            AND EXISTS (SELECT FROM structs.struct u
                JOIN structs.struct_attribute health ON health.id='0-'||u.id AND health.val=t.max_health
                JOIN structs.struct_attribute s ON s.id='1-'||u.id AND s.val IN (7,23,135,151)
                WHERE u.id=_hull AND u.owner=_actor AND u.id='5-'||u.index AND u.type=_kind
                  AND NOT u.is_destroyed AND u.location_type='fleet' AND u.location_id=f.id
                  AND u.operating_ambit=_ambit AND u.slot=_slot)
          END
    );
$$;

-- A NULL address validates the submitted intent before insertion. Subsequent
-- selection and send checks also bind the actual approved signing address.
-- Only the retry decision checks intent alone, after full eligibility failed.
-- Keep price limits, custody, owner, proof and authority mandatory in both.
CREATE FUNCTION signer.v024_depot_check(p_tx signer.tx,p_address varchar,intent_only boolean DEFAULT false)
RETURNS boolean LANGUAGE plpgsql STABLE AS $$
DECLARE
    cmd text:=p_tx.command;
    args jsonb:=p_tx.args;
    actor text:=p_tx.requested_player_id;
    obj text:=args->>0;
    other text:=args->>1;
    mask integer; kind integer; qty numeric; cost numeric;
    seller view.fleet_depot%ROWTYPE; offer view.fleet_depot_listing%ROWTYPE;
    hull structs.struct%ROWTYPE;
BEGIN
    IF cmd IN ('permission-grant-on-object','permission-revoke-on-object','permission-set-on-object',
               'permission-guild-rank-set','permission-guild-rank-revoke') THEN
        -- Never turn a pre-existing grant on the reserved prefix into
        -- authority over a depot first provisioned at the upgrade.
        IF obj LIKE '12-%' AND p_tx.prepared_height<4796000 THEN RETURN FALSE; END IF;
        IF NOT signer.v024_active() THEN RETURN obj NOT LIKE '12-%'; END IF;
        IF obj IS NULL OR p_tx.object_id IS DISTINCT FROM obj OR obj LIKE '5-%' THEN RETURN FALSE; END IF;
        IF obj NOT LIKE '12-%' THEN RETURN TRUE; END IF;
        IF args->>2 IS NULL OR (args->>2) !~ '^(0|[1-9][0-9]{0,3})$'
           OR NOT EXISTS (SELECT FROM structs.fleet_depot WHERE id=obj) THEN RETURN FALSE; END IF;
        mask:=(args->>2)::integer;
        IF cmd LIKE 'permission-guild-rank-%' THEN
            RETURN mask IN (16,1024) AND signer.permission_object_owner(obj)=other
               AND (cmd='permission-guild-rank-revoke' OR signer.v024_depot_uint(args->>3));
        END IF;
        RETURN (mask & ~1042)=0 AND (mask>0 OR cmd='permission-set-on-object');
    END IF;
    IF NOT signer.v024_active() OR p_tx.prepared_height<4796000 OR p_tx.module IS DISTINCT FROM 'structs'
        OR actor IS NULL OR obj IS NULL OR p_tx.object_id IS DISTINCT FROM obj
        OR jsonb_typeof(args) IS DISTINCT FROM 'array' OR jsonb_typeof(p_tx.flags) IS DISTINCT FROM 'object'
        OR EXISTS (SELECT FROM jsonb_array_elements(args) a WHERE jsonb_typeof(a)<>'string')
        OR EXISTS (SELECT FROM jsonb_each(p_tx.flags) f WHERE jsonb_typeof(f.value)<>'string')
        OR NOT EXISTS (SELECT FROM structs.player WHERE id=actor)
        OR (p_address IS NOT NULL AND NOT EXISTS (SELECT FROM structs.player_address
              WHERE address=p_address AND status='approved' AND player_id=actor))
        THEN RETURN FALSE; END IF;
    IF cmd IN ('vault-send','vault-ibc-transfer') THEN RETURN signer.v024_vault_check(p_tx,p_address); END IF;
    IF p_tx.flags<>'{}'::jsonb OR other IS NULL THEN RETURN FALSE; END IF;
    SELECT * INTO seller FROM view.fleet_depot WHERE id=obj;
    IF NOT FOUND THEN RETURN FALSE; END IF;
    IF cmd IN ('substation-fleet-depot-connect','substation-fleet-depot-disconnect') THEN
        IF jsonb_array_length(args)<>2 OR NOT EXISTS (SELECT FROM structs.substation WHERE id=other)
            THEN RETURN FALSE; END IF;
        IF cmd='substation-fleet-depot-connect' THEN
            RETURN seller.substation_id IS DISTINCT FROM other
               AND EXISTS (SELECT FROM structs.substation WHERE id=other AND deletion_pending IS FALSE)
               AND NOT EXISTS (SELECT FROM structs.grid WHERE id='5-'||other AND val>=18446744073709551615)
               AND (p_address IS NULL OR (signer.permission_check(p_address,obj,1024)
                                          AND signer.station_connection_check(p_address,other)));
        END IF;
        RETURN seller.substation_id IS NOT DISTINCT FROM other AND
            (p_address IS NULL OR signer.permission_check(p_address,obj,1024)
                               OR signer.permission_check(p_address,other,2));
    END IF;

    IF cmd='fleet-depot-sell' THEN
        IF jsonb_array_length(args)<>7 OR NOT signer.v024_depot_uint(args->>3) THEN RETURN FALSE; END IF;
        SELECT * INTO hull FROM structs.struct WHERE id=other AND owner=actor AND NOT is_destroyed;
        IF NOT FOUND THEN RETURN FALSE; END IF;
        kind:=hull.type;
    ELSE
        IF other !~ '^([2-9]|1[0-3])$' THEN RETURN FALSE; END IF;
        kind:=other::int;
    END IF;
    SELECT * INTO offer FROM view.fleet_depot_listing WHERE depot_id=obj AND type_id=kind;
    IF NOT FOUND THEN RETURN FALSE; END IF;
    CASE cmd
        WHEN 'fleet-depot-update-listing' THEN
            IF jsonb_array_length(args)<>5 OR NOT signer.v024_depot_uint(args->>2,true)
              OR NOT signer.v024_depot_uint(args->>3,true) OR NOT signer.v024_depot_uint(args->>4,true)
              THEN RETURN FALSE; END IF;
            RETURN (offer.bid,offer.ask,offer.maximum) IS DISTINCT FROM
                ((args->>2)::numeric,(args->>3)::numeric,(args->>4)::numeric)
                AND (p_address IS NULL OR signer.permission_check(p_address,obj,16));
        WHEN 'fleet-depot-sabotage' THEN
            RETURN jsonb_array_length(args)=2 AND seller.shortage>0 AND offer.stock>0
                AND (p_address IS NULL OR signer.permission_check(p_address,actor,1));
        WHEN 'fleet-depot-sell' THEN
            RETURN seller.denom=args->>2 AND seller.substation_id IS NOT NULL
                AND offer.bid>=(args->>3)::numeric
                AND (p_address IS NULL OR signer.permission_check(p_address,actor,17))
                AND (intent_only OR (signer.v024_sale_available(seller,offer,(args->>3)::numeric)
                    AND signer.v024_ship_check(actor,kind,hull.operating_ambit,hull.slot,hull.id)))
                AND signer.v024_sell_receipt(actor,hull.id,kind,args->>4,args->>5,args->>6);
        WHEN 'fleet-depot-buy','fleet-depot-import' THEN
            IF jsonb_array_length(args)<>6 OR seller.denom<>args->>2 OR seller.substation_id IS NULL
                OR NOT signer.v024_depot_uint(args->>3) OR NOT signer.v024_depot_uint(args->>5,cmd='fleet-depot-buy')
                THEN RETURN FALSE; END IF;
            qty:=CASE WHEN cmd='fleet-depot-buy' THEN 1 ELSE (args->>5)::numeric END;
            cost:=qty*offer.ask;
            IF cost<=0 OR cost>(args->>3)::numeric OR
               (NOT intent_only AND (offer.ask_quantity IS NULL OR qty>offer.ask_quantity)) THEN RETURN FALSE; END IF;
            IF cmd='fleet-depot-buy' THEN
                IF (args->>5)::numeric>2147483647 THEN RETURN FALSE; END IF;
                RETURN (p_address IS NULL OR signer.permission_check(p_address,actor,17))
                    AND (intent_only OR (signer.v024_vault_funded(actor,seller.denom,cost)
                        AND signer.v024_ship_check(actor,kind,args->>4,(args->>5)::int,NULL)));
            END IF;
            RETURN obj<>args->>4 AND (p_address IS NULL OR signer.permission_check(p_address,args->>4,16))
                AND (intent_only OR signer.v024_vault_funded(args->>4,seller.denom,cost))
                AND EXISTS (SELECT FROM view.fleet_depot d JOIN view.fleet_depot_listing l ON l.depot_id=d.id
                    WHERE d.id=args->>4 AND d.substation_id IS NOT NULL AND l.type_id=kind
                      AND (intent_only OR (d.draw IS NOT NULL AND l.stock+qty<=l.maximum
                                           AND d.supply-d.draw>=qty*l.unit_draw)));
        ELSE RETURN FALSE;
    END CASE;
END $$;

CREATE FUNCTION signer.tx_fleet_depot_update_listing(
    _player_id varchar, _depot_id varchar, _type_id numeric, _bid numeric, _ask numeric, _maximum numeric )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_depot_id,'structs','fleet-depot-update-listing',
        jsonb_build_array(_depot_id,signer.uint64_argument(_type_id,'type id',false),signer.uint64_argument(_bid,'bid',true),signer.uint64_argument(_ask,'ask',true),signer.uint64_argument(_maximum,'maximum',true)),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_depot_id,'permission',16)));
END $$;

CREATE FUNCTION signer.tx_substation_fleet_depot_connect(
    _player_id varchar, _depot_id varchar, _substation_id varchar )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_depot_id,'structs','substation-fleet-depot-connect',
        jsonb_build_array(_depot_id,_substation_id),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_depot_id,'permission',1024),
                          jsonb_build_object('check_type','station-connection','object_id',_substation_id,'permission',1024)));
END $$;

CREATE FUNCTION signer.tx_substation_fleet_depot_disconnect(
    _player_id varchar, _depot_id varchar, _substation_id varchar )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_depot_id,'structs','substation-fleet-depot-disconnect',
        jsonb_build_array(_depot_id,_substation_id),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','energy','object_id',_depot_id,'permission',0)));
END $$;

CREATE FUNCTION signer.tx_fleet_depot_buy(
    _player_id varchar, _depot_id varchar, _type_id numeric, _denom varchar, _maximum_total numeric, _ambit varchar, _slot numeric )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_depot_id,'structs','fleet-depot-buy',
        jsonb_build_array(_depot_id,signer.uint64_argument(_type_id,'type id',false),_denom,signer.uint64_argument(_maximum_total,'maximum total',false),_ambit,signer.uint64_argument(_slot,'slot',true)),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_player_id,'permission',17)));
END $$;

CREATE FUNCTION signer.tx_fleet_depot_import(
    _player_id varchar, _source_depot_id varchar, _type_id numeric, _denom varchar, _maximum_total numeric, _recipient_depot_id varchar, _quantity numeric )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_source_depot_id,'structs','fleet-depot-import',
        jsonb_build_array(_source_depot_id,signer.uint64_argument(_type_id,'type id',false),_denom,signer.uint64_argument(_maximum_total,'maximum total',false),_recipient_depot_id,signer.uint64_argument(_quantity,'quantity',false)),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_recipient_depot_id,'permission',16)));
END $$;

CREATE FUNCTION signer.tx_fleet_depot_sell(
    _player_id varchar, _depot_id varchar, _struct_id varchar, _denom varchar, _minimum_total numeric, _reference_height numeric, _proof varchar, _nonce varchar )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_depot_id,'structs','fleet-depot-sell',
        jsonb_build_array(_depot_id,_struct_id,_denom,signer.uint64_argument(_minimum_total,'minimum total',false),signer.uint64_argument(_reference_height,'reference height',false),_proof,_nonce),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_player_id,'permission',17)));
END $$;

CREATE FUNCTION signer.tx_fleet_depot_sabotage(
    _player_id varchar, _depot_id varchar, _type_id numeric )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_depot_id,'structs','fleet-depot-sabotage',
        jsonb_build_array(_depot_id,signer.uint64_argument(_type_id,'type id',false)),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_player_id,'permission',1)));
END $$;

CREATE FUNCTION signer.tx_vault_send(
    _player_id varchar, _owner_id varchar, _recipient_owner_id varchar, _amount numeric, _denom varchar )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_owner_id,'structs','vault-send',
        jsonb_build_array(_owner_id,_recipient_owner_id,signer.coin_argument(_amount,_denom)),
        '{}'::jsonb,
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',CASE WHEN _owner_id LIKE '12-%' THEN _recipient_owner_id ELSE _owner_id END,'permission',16)));
END $$;

CREATE FUNCTION signer.tx_vault_ibc_transfer(
    _player_id varchar, _owner_id varchar, _source_channel varchar, _receiver varchar, _amount numeric, _denom varchar, _packet_timeout_height numeric DEFAULT 0, _packet_timeout_revision numeric DEFAULT 0, _packet_timeout_timestamp numeric DEFAULT 0, _packet_memo varchar DEFAULT '' )
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() THEN RAISE EXCEPTION 'requires v0.24.0' USING ERRCODE='55000'; END IF;
    PERFORM signer.create_transaction_v022(_player_id,_owner_id,'structs','vault-ibc-transfer',
        jsonb_build_array(_owner_id,_source_channel,_receiver,signer.coin_argument(_amount,_denom)),
        jsonb_strip_nulls(jsonb_build_object(
            'packet-timeout-height',nullif(signer.uint64_argument(_packet_timeout_height,'packet timeout height',true),'0'),
            'packet-timeout-revision',nullif(signer.uint64_argument(_packet_timeout_revision,'packet timeout revision',true),'0'),
            'packet-timeout-timestamp',nullif(signer.uint64_argument(_packet_timeout_timestamp,'packet timeout timestamp',true),'0'),
            'packet-memo',nullif(_packet_memo,''))),
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_owner_id,'permission',16)));
END $$;

REVOKE ALL ON FUNCTION
    signer.v024_depot_check(signer.tx,varchar,boolean),
    signer.v024_ship_check(text,int,text,int,text),
    signer.v024_sell_header(text,bigint),
    signer.v024_sale_available(view.fleet_depot,view.fleet_depot_listing,numeric),
    signer.v024_sell_receipt(text,text,int,text,text,text),
    signer.v024_vault_check(signer.tx,varchar),
    signer.v024_vault_source(varchar),
    signer.v024_vault_funded(text,text,numeric),
    signer.v024_depot_uint(text,boolean),
    signer.tx_fleet_depot_update_listing(varchar,varchar,numeric,numeric,numeric,numeric),
    signer.tx_substation_fleet_depot_connect(varchar,varchar,varchar),
    signer.tx_substation_fleet_depot_disconnect(varchar,varchar,varchar),
    signer.tx_fleet_depot_buy(varchar,varchar,numeric,varchar,numeric,varchar,numeric),
    signer.tx_fleet_depot_import(varchar,varchar,numeric,varchar,numeric,varchar,numeric),
    signer.tx_fleet_depot_sell(varchar,varchar,varchar,varchar,numeric,numeric,varchar,varchar),
    signer.tx_fleet_depot_sabotage(varchar,varchar,numeric),
    signer.tx_vault_send(varchar,varchar,varchar,numeric,varchar),
    signer.tx_vault_ibc_transfer(varchar,varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,varchar)
FROM PUBLIC,structs_webapp,structs_tsa;
GRANT EXECUTE ON FUNCTION
    signer.tx_fleet_depot_update_listing(varchar,varchar,numeric,numeric,numeric,numeric),
    signer.tx_substation_fleet_depot_connect(varchar,varchar,varchar),
    signer.tx_substation_fleet_depot_disconnect(varchar,varchar,varchar),
    signer.tx_fleet_depot_buy(varchar,varchar,numeric,varchar,numeric,varchar,numeric),
    signer.tx_fleet_depot_import(varchar,varchar,numeric,varchar,numeric,varchar,numeric),
    signer.tx_fleet_depot_sell(varchar,varchar,varchar,varchar,numeric,numeric,varchar,varchar),
    signer.tx_fleet_depot_sabotage(varchar,varchar,numeric),
    signer.tx_vault_send(varchar,varchar,varchar,numeric,varchar),
    signer.tx_vault_ibc_transfer(varchar,varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,varchar)
TO structs_webapp;
COMMIT;
