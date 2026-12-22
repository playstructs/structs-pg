-- Deploy structs-pg:v024-depot-history
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- Only the hull leg is history. Coin legs use the same purchase/sale
-- actions, and other actions can carry arbitrary bank denominations.
CREATE FUNCTION structs.is_depot_struct(denom text,action structs.ledger_action) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
    SELECT CASE WHEN action IN ('purchase','sale')
                THEN coalesce(denom ~ '^struct-([2-9]|1[0-3])$',false) ELSE false END
$$;
GRANT EXECUTE ON FUNCTION structs.is_depot_struct(text,structs.ledger_action) TO structs_indexer;

-- Update the shared bank aggregate for full rebuilds, address repairs and
-- reconciliation. Keep the hypertable, its triggers and stored rows intact.
-- The generated ledger.amount column needs whole units for new hull rows.

-- Replace in place so existing dependencies, ownership and grants survive.
-- Require each overload before CREATE OR REPLACE can assign default grants.
DO $check$
BEGIN
    PERFORM 'structs.api_inventory_address_expected(character varying[],boolean)'::regprocedure,
            'structs.inventory_notify()'::regprocedure,
            'structs.unit_display_format(numeric,text)'::regprocedure,
            'structs.unit_legacy_format(numeric,text)'::regprocedure;
END $check$;

CREATE OR REPLACE FUNCTION structs.api_inventory_address_expected(p_addresses character varying[] DEFAULT NULL::character varying[], p_current_claims boolean DEFAULT NULL::boolean)
 RETURNS TABLE(address character varying, denom text, balance numeric)
 LANGUAGE sql
 STABLE
AS $function$
    WITH mode AS (
        SELECT COALESCE(p_current_claims, EXISTS (
            SELECT 1 FROM structs.api_refresh_state
            WHERE model='inventory' AND inventory_authority='current-claims-v1'
        )) AS claims
    ), chain AS (
        SELECT min(chain_id) AS id FROM sync_state.sync_cursor HAVING count(*)=1
    ), bank AS (
        SELECT l.address, l.denom,
               SUM(CASE l.direction WHEN 'credit' THEN l.amount_p ELSE -l.amount_p END) AS balance
        FROM structs.ledger l, mode m
        WHERE l.address IS NOT NULL AND l.denom IS NOT NULL
          AND NOT structs.is_depot_struct(l.denom,l.action)
          AND (p_addresses IS NULL OR l.address=ANY(p_addresses))
          AND (NOT m.claims OR l.denom NOT IN ('ualpha.infused','ualpha.defusing'))
        GROUP BY l.address,l.denom
    ), candidates AS (
        SELECT ao.address FROM structs.asset_owner ao, mode m
        WHERE m.claims AND (p_addresses IS NULL OR ao.address=ANY(p_addresses))
        UNION
        SELECT s.address FROM sync_state.native_staking_snapshot s JOIN chain c ON c.id=s.chain_id, mode m
        WHERE m.claims AND (p_addresses IS NULL OR s.address=ANY(p_addresses))
        UNION
        SELECT i.address FROM structs.infusion i, mode m
        WHERE m.claims AND (p_addresses IS NULL OR i.address=ANY(p_addresses))
        UNION
        SELECT l.address FROM structs.ledger l, mode m
        WHERE m.claims AND l.denom IN ('ualpha.infused','ualpha.defusing')
          AND l.address IS NOT NULL AND (p_addresses IS NULL OR l.address=ANY(p_addresses))
    )
    SELECT b.address,b.denom::TEXT,b.balance FROM bank b
    UNION ALL
    SELECT * FROM structs.api_inventory_current_claims(ARRAY(SELECT c.address FROM candidates c));
$function$;

CREATE OR REPLACE FUNCTION structs.inventory_notify()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
    _owner structs.asset_owner%ROWTYPE;
    _counterparty structs.asset_owner%ROWTYPE;
    _guild_id TEXT;
    _player_id TEXT;
    _subject TEXT;
    _metadata JSONB;
    _payload TEXT;
BEGIN
    IF structs.is_depot_struct(NEW.denom,NEW.action) THEN RETURN NEW; END IF;
    SELECT * INTO _owner FROM structs.asset_owner WHERE address = NEW.address;
    SELECT * INTO _counterparty FROM structs.asset_owner WHERE address = NEW.counterparty;
    _guild_id := COALESCE(NULLIF(_owner.guild_id, ''), 'noGuild');
    _player_id := CASE WHEN _owner.owner_type = 'player' THEN _owner.owner_id ELSE 'noPlayer' END;
    _subject := 'structs.inventory.' || NEW.denom || '.' || _guild_id || '.' || _player_id || '.' || COALESCE(NEW.address, 'noAddress');
    _metadata := jsonb_build_object(
        'subject', _subject, 'category', NEW.action,
        'guild_id', _guild_id, 'player_id', _player_id,
        'owner_type', _owner.owner_type, 'owner_id', _owner.owner_id, 'is_vault', COALESCE(_owner.is_vault, FALSE),
        'counterparty_player_id', CASE WHEN _counterparty.owner_type = 'player' THEN _counterparty.owner_id ELSE 'noPlayer' END,
        'counterparty_guild_id', COALESCE(NULLIF(_counterparty.guild_id, ''), 'noGuild'),
        'counterparty_owner_type', _counterparty.owner_type, 'counterparty_owner_id', _counterparty.owner_id,
        'amount_p_exact', NEW.amount_p::TEXT, 'id_exact', NEW.id::TEXT,
        'block_height_exact', NEW.block_height::TEXT
    );
    _payload := (to_jsonb(NEW) || _metadata)::TEXT;
    IF octet_length(_payload) > 7995 THEN
        -- A notification is invalidation, never the sole payment evidence.
        -- Keep the row/source identity so clients can fetch the full record.
        _payload := (_metadata || jsonb_build_object(
            'id', NEW.id, 'time', NEW.time, 'block_height', NEW.block_height,
            'chain_id', NEW.chain_id, 'tx_index', NEW.tx_index,
            'msg_index', NEW.msg_index, 'event_index', NEW.event_index,
            'stub', TRUE))::TEXT;
    END IF;
    PERFORM pg_notify('grass', _payload);
    RETURN NEW;
END
$function$;

CREATE OR REPLACE FUNCTION structs.unit_display_format(_amount numeric, _denom text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
    DECLARE
        format_amount TEXT;
        format_exp INTEGER;
        format_postfix TEXT;

        current_length INTEGER;

        format_token_big TEXT;
        format_token_small TEXT;
    BEGIN

        IF _denom ~ '^struct-([2-9]|1[0-3])$' THEN RETURN trim_scale(_amount)::text || ' ' || _denom; END IF;
        _denom := REPLACE(_denom, '.infused','');
        _denom := REPLACE(_denom, '.defusing','');

        current_length := LENGTH(floor(abs(_amount))::CHARACTER VARYING);

        IF _denom = 'ualpha' THEN

            format_exp := CASE
                             WHEN _amount = 0 THEN 6                        -- zero reads as 0g
                             WHEN current_length >= 18 THEN 18              -- 'talpha' Teragram
                             WHEN current_length between 10 AND 17 THEN 9   -- 'kalpha' Kilogram
                             WHEN current_length between 6 AND 9 THEN 6     -- 'alpha'  gram
                             WHEN current_length between 3 AND 5 THEN 3     -- 'malpha' milligram
                             WHEN current_length between 0 AND 2 THEN 0     -- 'ualpha' microgram
                        END;


            format_postfix := CASE format_exp
                                  WHEN 18 THEN 'Tg'
                                  WHEN 9 THEN 'Kg'
                                  WHEN 6 THEN 'g'
                                  WHEN 3 THEN 'mg'
                                  WHEN 0 THEN 'μg'
                              END;

        ELSIF _denom LIKE 'uguild%' THEN

            SELECT guild_meta.denom->>'0', guild_meta.denom->>'6' INTO format_token_small, format_token_big FROM structs.guild_meta WHERE guild_meta.id = trim(_denom,'uguild.') ;

            format_exp := CASE
                            WHEN _amount = 0 THEN 6                      -- zero reads in the display token
                            WHEN current_length >= 6 THEN 6              -- guild.
                            WHEN current_length between 0 AND 5 THEN 0   -- uguild.
                          END;


            format_postfix := CASE format_exp
                                  WHEN 6 THEN COALESCE (format_token_big, SUBSTRING(_denom, 2, length(_denom)-1))
                                  WHEN 0 THEN COALESCE (format_token_small,_denom)
                                 END;

        ELSIF _denom = 'milliwatt' THEN

            format_exp := CASE
                           WHEN _amount = 0 THEN 3                      -- zero reads as 0W
                           WHEN current_length >= 16 THEN 15            -- terawatt
                           WHEN current_length between 10 AND 15 THEN 9 -- megawatt
                           WHEN current_length between 6 AND 9 THEN 6   -- kilowatt
                           WHEN current_length between 3 AND 5 THEN 3   -- watt
                           WHEN current_length between 0 AND 2 THEN 0   -- milliwatt
                          END;


            format_postfix := CASE format_exp
                                  WHEN 15 THEN 'TW'
                                  WHEN 9 THEN 'MW'
                                  WHEN 6 THEN 'KW'
                                  WHEN 3 THEN 'W'
                                  WHEN 0 THEN 'mW'
                END;

        ELSIF _denom = 'ore' THEN

            format_exp := CASE
                           WHEN current_length >= 12 THEN 12            -- teragram
                           WHEN current_length between 4 AND 11 THEN 3  -- kilogram
                           WHEN current_length between 0 AND 3 THEN 0   -- gram
                          END;

            format_postfix := CASE format_exp
                                  WHEN 12 THEN 'Tg'
                                  WHEN 3 THEN 'Kg'
                                  WHEN 0 THEN 'g'
                END;

        ELSE
            RETURN NULL;
        END IF;

        format_amount := trim_scale(ROUND(_amount / (10::NUMERIC ^ format_exp), 2))::TEXT || format_postfix;

        RETURN format_amount;
    END
    $function$;

CREATE OR REPLACE FUNCTION structs.unit_legacy_format(amount numeric, denom text)
 RETURNS numeric
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
    DECLARE
        legacy_amount NUMERIC;
    BEGIN
        IF denom ~ '^struct-([2-9]|1[0-3])$' THEN RETURN amount; END IF;
        denom := REPLACE(denom, '.infused','');
        denom := REPLACE(denom, '.defusing','');

        IF denom = 'ualpha' THEN
            legacy_amount := floor(amount / 1000000);

        ELSIF denom LIKE 'uguild%' THEN
            legacy_amount := floor(amount / 1000000);

        ELSIF denom = 'milliwatt' THEN
            legacy_amount := floor(amount / 1000);

        ELSIF denom = 'ore' THEN
            legacy_amount := amount;
        END IF;

        RETURN legacy_amount;
    END
    $function$;

COMMIT;
