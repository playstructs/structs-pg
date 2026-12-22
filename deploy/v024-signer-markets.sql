-- Deploy structs-pg:v024-signer-markets to pg
BEGIN;
SET LOCAL lock_timeout = '5s';

-- The keeper scans a height's expiration keys in byte order. An existing
-- agreement may keep its slot if encountered before the 256-entry cutoff.
CREATE INDEX agreement_expiration_idx ON structs.agreement(end_block,id COLLATE "C");

CREATE FUNCTION signer.v024_expiration_has_room(_end_block numeric,_agreement_id varchar DEFAULT '')
RETURNS boolean LANGUAGE sql STABLE STRICT SET search_path=pg_catalog,pg_temp AS $$
    SELECT count(*)<256 OR bool_or(bucket.id=_agreement_id)
    FROM (
        SELECT id FROM structs.agreement
        WHERE end_block=_end_block ORDER BY id COLLATE "C" LIMIT 256
    ) bucket
$$;

CREATE FUNCTION signer.v024_priority_denoms_valid(_denoms text[]) RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,pg_temp AS $$
    SELECT coalesce(array_ndims(_denoms)=1 AND cardinality(_denoms) BETWEEN 1 AND 100
        AND (SELECT count(DISTINCT d) FROM unnest(_denoms) d
             WHERE d ~ '^[a-zA-Z][a-zA-Z0-9/:._-]{2,127}$')=cardinality(_denoms),false)
$$;

-- A range can include non-multiples but must contain a positive whole unit.
CREATE FUNCTION signer.v024_capacity_range(_minimum numeric,_maximum numeric,_unit numeric)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,pg_temp AS $$
    SELECT coalesce(_unit BETWEEN 1 AND 18446744073709551615 AND trunc(_unit)=_unit
        AND _minimum BETWEEN 0 AND _maximum AND _maximum <= 18446744073709551615
        AND greatest(_maximum,1) - mod(greatest(_maximum,1),nullif(_unit,0))
            >= greatest(_minimum,1), false)
$$;

CREATE FUNCTION signer.v024_station_available(_station varchar)
RETURNS numeric LANGUAGE sql STABLE SET search_path=pg_catalog,pg_temp AS $$
    SELECT coalesce((SELECT greatest(0,div(cap.val*9,10)-coalesce(used.val,0))
        FROM structs.substation s
        JOIN structs.grid cap ON cap.id='2-'||s.id
        LEFT JOIN structs.grid used ON used.id='3-'||s.id
        WHERE s.id=_station AND NOT s.deletion_pending),0)
$$;

-- Price the discarded fraction of the old service before rebasing capacity.
-- Amounts are exact base units, measured at the reported indexed block.
CREATE FUNCTION signer.v024_agreement_resize_quote(_agreement_id varchar,_new_capacity numeric)
RETURNS TABLE (height bigint, capacity numeric, remaining_blocks numeric, new_duration numeric,
    new_end_block numeric, denom varchar, cancelled numeric, penalty numeric, refund numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
    WITH source AS (
        SELECT c.height AS h,a.capacity AS original,a.end_block-greatest(c.height,a.start_block) AS remaining,
               p.rate_capacity AS unit,p.rate_amount AS rate,p.rate_denom AS currency,p.consumer_cancellation_penalty AS fee,
               p.duration_minimum AS min_duration,p.duration_maximum AS max_duration
        FROM structs.agreement a
        JOIN structs.provider p ON p.id=a.provider_id
        JOIN structs.production_clock c ON c.chain_id='structstestnet-111'
        WHERE a.id=_agreement_id AND EXISTS (SELECT FROM structs.api_readiness() r
            WHERE r.protocol='v0.24.0' AND r.data_ready AND r.indexed_height::bigint=c.height)
          AND NOT p.closing AND NOT p.reserve_set_aside AND p.collateral_reserve IS NOT NULL
          AND p.consumer_cancellation_penalty BETWEEN 0 AND 1
          AND p.rate_amount >= 0 AND p.rate_denom IS NOT NULL
          AND a.end_block>greatest(c.height,a.start_block) AND a.capacity>0
          AND mod(a.capacity,p.rate_capacity)=0 AND mod(_new_capacity,p.rate_capacity)=0
          AND _new_capacity BETWEEN p.capacity_minimum AND p.capacity_maximum
          AND _new_capacity>0 AND _new_capacity<>a.capacity
          AND (_new_capacity < a.capacity OR _new_capacity-a.capacity<=signer.v024_station_available(p.substation_id))
    ), rescaled AS (
        SELECT s.*, div(remaining*original,nullif(_new_capacity,0)) AS duration FROM source s
    ), amounts AS (
        SELECT r.*, rate*(remaining*div(original,unit)-duration*div(_new_capacity,unit)) AS lost
        FROM rescaled r WHERE duration BETWEEN greatest(1,min_duration) AND max_duration
          AND h+duration<=9223372036854775807
          AND signer.v024_expiration_has_room(h+duration,_agreement_id)
    )
    SELECT h,_new_capacity,remaining,duration,h+duration,currency,lost,ceil(lost*fee),lost-ceil(lost*fee) FROM amounts
$$;

-- Scoped claim callers can check a stored revocation, without gaining access
-- to arbitrary market predicates or changing the invoker's ownership checks.
CREATE FUNCTION signer.v024_revoke_flags_valid(_tx_id integer) RETURNS boolean
LANGUAGE sql STABLE STRICT SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
    SELECT EXISTS (
        SELECT FROM signer.tx t WHERE t.id=_tx_id AND t.contract='v022-1'
            AND t.command='address-revoke' AND signer.v024_active()
            AND t.flags=jsonb_build_object('priority-denoms',t.flags->>'priority-denoms')
            AND signer.v024_priority_denoms_valid(string_to_array(t.flags->>'priority-denoms',','))
    )
$$;

CREATE OR REPLACE FUNCTION signer.address_management_check(_tx_id integer) RETURNS boolean
LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM signer.tx t JOIN structs.player_address pa ON pa.address=t.args->>0 AND pa.status='approved'
        JOIN structs.player p ON p.id=pa.player_id
        WHERE t.id=_tx_id AND t.module='structs'
            AND (t.flags='{}'::jsonb OR signer.v024_revoke_flags_valid(t.id))
            AND t.args=jsonb_build_array(pa.address)
            AND pa.address ~ '^structs1[ac-hj-np-z02-9]{38}$'
            AND NOT EXISTS (SELECT 1 FROM structs.vault v WHERE v.address=pa.address)
            AND (t.command='player-update-primary-address'
                OR (t.command='address-revoke' AND pa.address IS DISTINCT FROM p.primary_address))
            AND EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id
                AND rule.check_type='address-owner' AND rule.object_id=pa.address
                AND rule.permission=CASE WHEN t.command='address-revoke' THEN 8 ELSE 33554431 END
                AND rule.subject_id='' AND rule.operation='')
    );
$$;

-- Validate against current ownership, pricing and projected power at each
-- authorization boundary. Authority rows remain independently mandatory.
-- A NULL address denotes validation before signer.tx_authority is populated.
CREATE FUNCTION signer.v024_markets_check(p_tx signer.tx, p_address varchar)
RETURNS boolean LANGUAGE plpgsql STABLE SET search_path=pg_catalog,pg_temp AS $$
DECLARE
    cmd text := p_tx.command::text;
    a jsonb := p_tx.args;
    f jsonb := p_tx.flags;
    first_id varchar := a->>0;
    selected varchar;
    item structs.agreement;
    offer structs.provider;
    rate_capacity numeric;
    basis numeric;
    amount numeric;
    cap numeric;
    duration numeric;
    expires numeric;
    deposit numeric;
    height bigint;
    limit_amount constant numeric := 115792089237316195423570985008687907853269984665640564039457584007913129639935;
BEGIN
    IF cmd NOT LIKE 'agreement-%' AND cmd NOT LIKE 'provider-%'
       AND cmd NOT IN ('address-revoke','player-send') THEN RETURN TRUE; END IF;
    IF NOT signer.v024_active() THEN
        RETURN cmd<>'provider-recover-balance'
            AND NOT (f ?| ARRAY['rate-capacity','batch-size','priority-denoms','from-owner-id']);
    END IF;
    IF p_tx.module IS DISTINCT FROM 'structs' OR jsonb_typeof(f) IS DISTINCT FROM 'object'
       OR jsonb_typeof(a) IS DISTINCT FROM 'array' OR first_id IS NULL
       OR EXISTS (SELECT FROM jsonb_array_elements(a) x WHERE jsonb_typeof(x)<>'string')
       OR EXISTS (SELECT FROM jsonb_each(f) x WHERE jsonb_typeof(x.value)<>'string')
    THEN RETURN FALSE; END IF;
    IF cmd='address-revoke' THEN
        RETURN jsonb_array_length(a)=1 AND (f='{}' OR (f- 'priority-denoms'='{}'
            AND signer.v024_priority_denoms_valid(string_to_array(f->>'priority-denoms',','))))
            AND EXISTS (SELECT FROM structs.player_address pa JOIN structs.player p ON p.id=pa.player_id
                WHERE pa.address=first_id AND pa.status='approved' AND pa.address IS DISTINCT FROM p.primary_address
                  AND NOT EXISTS (SELECT FROM structs.vault v WHERE v.address=first_id)
                  AND (p_address IS NULL OR signer.permission_check(p_address,p.id,8)));
    END IF;
    IF cmd='player-send' THEN
        IF jsonb_array_length(a)<>3 OR (a->>1) !~ '^structs1[ac-hj-np-z02-9]{38,84}$'
            OR (a->>2) !~ '^[1-9][0-9]{0,77}[a-zA-Z][a-zA-Z0-9/:._-]{2,127}$'
            OR f-'from-owner-id'<>'{}'
        THEN RETURN FALSE; END IF;
        IF f ? 'from-owner-id' THEN
            selected := f->>'from-owner-id';
            IF signer.v024_vault_source(selected) IS DISTINCT FROM first_id
                OR EXISTS (SELECT FROM structs.vault WHERE address=first_id AND owner_id<>selected)
                OR EXISTS (SELECT FROM structs.player_address WHERE address=first_id AND status='approved')
            THEN RETURN FALSE; END IF;
        ELSE
            SELECT owner_id INTO selected FROM structs.asset_owner WHERE address=first_id;
        END IF;
        RETURN selected IS NOT NULL AND signer.permission_object_owner(selected) IS NOT NULL
            AND selected ~ '^[01]-[1-9][0-9]*$'
            AND (p_address IS NULL OR signer.permission_check(p_address,selected,16));
    END IF;
    IF first_id IS DISTINCT FROM p_tx.object_id THEN RETURN FALSE; END IF;
    IF cmd='provider-create' THEN
        IF jsonb_array_length(a)<>9 OR f-ARRAY['owner-id','rate-capacity']<>'{}'
           OR coalesce(f->>'rate-capacity','1') !~ '^[1-9][0-9]{0,19}$'
           OR (a->>2) NOT IN ('openMarket','guildMarket','closedMarket')
           OR (a->>1) !~ '^(0|[1-9][0-9]{0,77})[a-zA-Z][a-zA-Z0-9/:._-]{2,127}$'
           OR (a->>3) !~ '^(1|0([.][0-9]{1,18})?)$' OR (a->>4) !~ '^(1|0([.][0-9]{1,18})?)$'
           OR EXISTS (SELECT FROM generate_series(5,8) i WHERE (a->>i) !~ '^(0|[1-9][0-9]{0,19})$')
        THEN RETURN FALSE; END IF;
        rate_capacity := coalesce(f->>'rate-capacity','1')::numeric;
        selected := coalesce(f->>'owner-id',p_tx.requested_player_id);
        RETURN selected ~ '^[01]-[1-9][0-9]*$' AND signer.permission_object_owner(selected) IS NOT NULL
            AND EXISTS (SELECT FROM structs.substation WHERE id=first_id AND NOT deletion_pending)
            AND signer.v024_capacity_range((a->>5)::numeric,(a->>6)::numeric,rate_capacity)
            AND (a->>7)::numeric<=(a->>8)::numeric AND (a->>8)::numeric<=18446744073709551615
            AND (p_address IS NULL OR (signer.permission_check(p_address,first_id,256)
                AND (selected NOT LIKE '0-%' OR signer.permission_check(p_address,selected,256))));
    END IF;
    IF cmd='provider-recover-balance' THEN
        RETURN jsonb_array_length(a)=1 AND f='{}'
           AND NOT EXISTS (SELECT FROM structs.provider WHERE id=first_id)
           AND EXISTS (SELECT FROM structs.provider_recovery r WHERE r.provider_id=first_id
                AND r.owner_id ~ '^[01]-[1-9][0-9]*$' AND signer.permission_object_owner(r.owner_id::varchar) IS NOT NULL
                AND (p_address IS NULL OR signer.permission_check(p_address,r.owner_id::varchar,16)));
    END IF;
    IF cmd LIKE 'provider-%' THEN
        SELECT * INTO offer FROM structs.provider WHERE id=first_id;
        IF NOT FOUND THEN RETURN FALSE; END IF;
        IF p_address IS NOT NULL AND NOT signer.permission_check(p_address,first_id,
          CASE cmd WHEN 'provider-delete' THEN 8 WHEN 'provider-withdraw-balance' THEN 131072 ELSE 4 END)
        THEN RETURN FALSE; END IF;
        IF cmd='provider-delete' THEN
            -- Deletion must remain available even for a set-aside or closing provider.
            RETURN jsonb_array_length(a)=1 AND f-'batch-size'='{}'
                AND coalesce(f->>'batch-size','32') ~ '^([1-9]|[12][0-9]|3[0-2])$';
        END IF;
        IF f<>'{}' OR jsonb_array_length(a)<>2 THEN RETURN FALSE; END IF;
        IF cmd='provider-withdraw-balance' THEN
            RETURN (a->>1)='' OR (a->>1) ~ '^structs1[ac-hj-np-z02-9]{38,84}$';
        ELSIF cmd='provider-update-access-policy' THEN
            -- The existing update API accepts both indexed names and CLI spellings.
            RETURN (a->>1) IN ('openMarket','guildMarket','closedMarket','open-market','guild-market','closed-market');
        END IF;
        IF (a->>1) !~ '^(0|[1-9][0-9]{0,19})$' THEN RETURN FALSE; END IF;
        amount := (a->>1)::numeric;
        RETURN amount<=18446744073709551615 AND CASE cmd
            WHEN 'provider-update-capacity-minimum' THEN signer.v024_capacity_range(amount,offer.capacity_maximum,offer.rate_capacity)
            WHEN 'provider-update-capacity-maximum' THEN signer.v024_capacity_range(offer.capacity_minimum,amount,offer.rate_capacity)
            WHEN 'provider-update-duration-minimum' THEN amount<=offer.duration_maximum
            WHEN 'provider-update-duration-maximum' THEN amount>=offer.duration_minimum
            ELSE FALSE END;
    END IF;

    SELECT c.height INTO height FROM structs.production_clock c WHERE c.chain_id=p_tx.chain_id;
    IF NOT FOUND THEN RETURN FALSE; END IF;
    IF cmd='agreement-open' THEN
        selected := coalesce(f->>'owner-id',p_tx.requested_player_id);
        SELECT * INTO offer FROM structs.provider WHERE id=first_id;
        IF NOT FOUND OR offer.access_policy NOT IN ('openMarket','guildMarket')
            OR f-'owner-id'<>'{}' OR jsonb_array_length(a)<>3
            OR (a->>1) !~ '^[1-9][0-9]{0,19}$' OR (a->>2) !~ '^[1-9][0-9]{0,19}$'
            OR selected !~ '^[01]-[1-9][0-9]*$' OR signer.permission_object_owner(selected) IS NULL
            OR (p_address IS NOT NULL AND NOT signer.can_open_agreement(p_address,first_id,selected))
        THEN RETURN FALSE; END IF;
        cap := (a->>2)::numeric;
        duration := (a->>1)::numeric;
        expires := height+duration;
        IF (cap BETWEEN offer.capacity_minimum AND offer.capacity_maximum
            AND cap<=signer.v024_station_available(offer.substation_id)) IS NOT TRUE
        THEN RETURN FALSE; END IF;
        basis := duration;
    ELSE
        SELECT * INTO item FROM structs.agreement WHERE id=first_id;
        IF NOT FOUND OR f<>'{}' OR (p_address IS NOT NULL AND NOT signer.permission_check(p_address,first_id,4))
        THEN RETURN FALSE; END IF;
        IF cmd='agreement-close' THEN RETURN jsonb_array_length(a)=1; END IF;
        IF jsonb_array_length(a)<>2 OR (a->>1) !~ '^[1-9][0-9]{0,19}$' OR item.end_block<=height
        THEN RETURN FALSE; END IF;
        amount := (a->>1)::numeric;
        IF amount>18446744073709551615 THEN RETURN FALSE; END IF;
        IF cmd IN ('agreement-capacity-increase','agreement-capacity-decrease') THEN
            cap := item.capacity + CASE WHEN cmd='agreement-capacity-increase' THEN amount ELSE -amount END;
            RETURN EXISTS (SELECT FROM signer.v024_agreement_resize_quote(first_id,cap));
        END IF;
        IF cmd<>'agreement-duration-increase' OR (p_address IS NOT NULL
            AND NOT signer.permission_check(p_address,item.owner,16)) THEN RETURN FALSE; END IF;
        SELECT * INTO offer FROM structs.provider WHERE id=item.provider_id;
        IF NOT FOUND THEN RETURN FALSE; END IF;
        -- Extension preserves the capacity even after its advertised bounds change.
        cap := item.capacity;
        expires := item.end_block + amount;
        duration := expires - item.start_block;
        basis := amount;
    END IF;
    IF offer.closing OR offer.reserve_set_aside OR offer.collateral_reserve IS NULL
        OR offer.rate_amount IS NULL OR offer.rate_amount<0 OR offer.rate_denom IS NULL
        OR (duration BETWEEN offer.duration_minimum AND offer.duration_maximum) IS NOT TRUE
        OR cap IS NULL OR cap<=0 OR mod(cap,offer.rate_capacity)<>0 OR expires>9223372036854775807
        OR NOT signer.v024_expiration_has_room(expires)
    THEN RETURN FALSE; END IF;
    deposit := div(cap,offer.rate_capacity)*offer.rate_amount;
    RETURN deposit*duration<=limit_amount
        AND ceil(offer.collateral_reserve)+offer.pending_earnings+deposit*basis<=limit_amount;
END $$;

CREATE FUNCTION signer.tx_provider_create(
    _player_id varchar,_substation_id varchar,_rate_denom varchar,_rate_amount numeric,
    _access_policy varchar,_provider_penalty numeric,_consumer_penalty numeric,_capacity_min numeric,
    _capacity_max numeric,_duration_min numeric,_duration_max numeric,_owner_id varchar,_rate_capacity numeric)
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE
    selected varchar := signer.select_asset_owner(_player_id,_owner_id);
    checks jsonb := jsonb_build_array(jsonb_build_object('check_type','object','object_id',_substation_id,'permission',256));
BEGIN
    IF NOT signer.v024_active() OR _access_policy IS NULL OR _access_policy NOT IN ('openMarket','guildMarket','closedMarket')
       OR NOT signer.v024_capacity_range(_capacity_min,_capacity_max,_rate_capacity)
       OR _duration_min>_duration_max THEN
        RAISE EXCEPTION 'provider requires v0.24, a valid policy, and a range containing a whole rate increment' USING ERRCODE='22023';
    END IF;
    IF selected LIKE '0-%' THEN
        checks := checks || jsonb_build_array(jsonb_build_object('check_type','object','object_id',selected,'permission',256));
    END IF;
    PERFORM signer.create_transaction_v022(_player_id,_substation_id,'structs','provider-create',
        jsonb_build_array(_substation_id,signer.coin_argument(_rate_amount,_rate_denom,TRUE),_access_policy,
            signer.penalty_argument(_provider_penalty),signer.penalty_argument(_consumer_penalty),
            signer.uint64_argument(_capacity_min,'capacity minimum'),signer.uint64_argument(_capacity_max,'capacity maximum'),
            signer.uint64_argument(_duration_min,'duration minimum'),signer.uint64_argument(_duration_max,'duration maximum')),
        jsonb_build_object('owner-id',selected,'rate-capacity',signer.uint64_argument(_rate_capacity,'rate capacity',FALSE)),checks);
END $$;

CREATE FUNCTION signer.tx_provider_delete(_player_id varchar,_provider_id varchar,_batch_size integer)
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() OR _batch_size IS NULL OR _batch_size NOT BETWEEN 1 AND 32 THEN
        RAISE EXCEPTION 'provider batch deletion requires v0.24 and a batch of 1 to 32' USING ERRCODE='22023';
    END IF;
    PERFORM signer.create_transaction_v022(_player_id,_provider_id,'structs','provider-delete',
        jsonb_build_array(_provider_id),jsonb_build_object('batch-size',_batch_size::text),
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_provider_id,'permission',8)));
END $$;

CREATE FUNCTION signer.tx_provider_recover_balance(_player_id varchar,_provider_id varchar)
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE selected varchar;
BEGIN
    SELECT owner_id INTO selected FROM structs.provider_recovery WHERE provider_id=_provider_id;
    IF NOT FOUND OR NOT signer.v024_active() OR EXISTS (SELECT FROM structs.provider WHERE id=_provider_id) THEN
        RAISE EXCEPTION 'provider has no outstanding v0.24 recovery' USING ERRCODE='22023';
    END IF;
    PERFORM signer.create_transaction_v022(_player_id,_provider_id,'structs','provider-recover-balance',
        jsonb_build_array(_provider_id),'{}',
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',selected,'permission',16)));
END $$;

CREATE FUNCTION signer.tx_address_revoke(_player_id varchar,_address_to_revoke varchar,_priority_denoms text[])
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() OR NOT signer.v024_priority_denoms_valid(_priority_denoms)
       OR NOT EXISTS (SELECT FROM structs.player_address pa JOIN structs.player p ON p.id=pa.player_id
           WHERE pa.address=_address_to_revoke AND pa.status='approved' AND pa.address IS DISTINCT FROM p.primary_address
             AND NOT EXISTS (SELECT FROM structs.vault WHERE address=pa.address)) THEN
        RAISE EXCEPTION 'expected v0.24, registered secondary address and 1 to 100 distinct priority denominations' USING ERRCODE='22023';
    END IF;
    PERFORM signer.create_transaction_v022(_player_id,_player_id,'structs','address-revoke',
        jsonb_build_array(_address_to_revoke),jsonb_build_object('priority-denoms',array_to_string(_priority_denoms,',')),
        jsonb_build_array(jsonb_build_object('check_type','address-owner','object_id',_address_to_revoke,'permission',8)));
END $$;

CREATE FUNCTION signer.tx_player_send(_player_id varchar,_from_address varchar,_to_address varchar,
                                      _amount numeric,_denom varchar,_from_owner_id varchar)
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF NOT signer.v024_active() OR _from_address IS NULL OR nullif(_to_address,'') IS NULL
       OR signer.v024_vault_source(_from_owner_id) IS DISTINCT FROM _from_address
       OR signer.permission_object_owner(_from_owner_id) IS NULL THEN
        RAISE EXCEPTION 'expected v0.24, exact player or guild vault source and recipient' USING ERRCODE='22023';
    END IF;
    PERFORM signer.create_transaction_v022(_player_id,_player_id,'structs','player-send',
        jsonb_build_array(_from_address,_to_address,signer.wallet_coin_argument(_amount,_denom)),
        jsonb_build_object('from-owner-id',_from_owner_id),
        jsonb_build_array(jsonb_build_object('check_type','object','object_id',_from_owner_id,'permission',16)));
END $$;

REVOKE ALL ON FUNCTION signer.v024_priority_denoms_valid(text[]),
    signer.v024_expiration_has_room(numeric,varchar),
    signer.v024_capacity_range(numeric,numeric,numeric), signer.v024_station_available(varchar),
    signer.v024_markets_check(signer.tx,varchar)
FROM PUBLIC,structs_webapp,structs_tsa;

REVOKE ALL ON FUNCTION signer.tx_provider_create(varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,numeric,numeric,numeric,varchar,numeric),
    signer.tx_provider_delete(varchar,varchar,integer), signer.tx_provider_recover_balance(varchar,varchar),
    signer.tx_address_revoke(varchar,varchar,text[]), signer.tx_player_send(varchar,varchar,varchar,numeric,varchar,varchar),
    signer.v024_agreement_resize_quote(varchar,numeric)
FROM PUBLIC,structs_webapp,structs_tsa;
GRANT EXECUTE ON FUNCTION signer.tx_provider_create(varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,numeric,numeric,numeric,varchar,numeric),
    signer.tx_provider_delete(varchar,varchar,integer), signer.tx_provider_recover_balance(varchar,varchar),
    signer.tx_address_revoke(varchar,varchar,text[]), signer.tx_player_send(varchar,varchar,varchar,numeric,varchar,varchar),
    signer.v024_agreement_resize_quote(varchar,numeric)
TO structs_webapp;
COMMIT;
