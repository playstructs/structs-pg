-- Revert structs-pg:v024-signer-depot from pg
BEGIN;
SET LOCAL lock_timeout='5s';
DO $$
BEGIN
    IF signer.v024_active() OR EXISTS (
      SELECT FROM signer.tx WHERE command::text IN (
        'fleet-depot-update-listing','substation-fleet-depot-connect','substation-fleet-depot-disconnect','fleet-depot-buy','fleet-depot-import','fleet-depot-sell','fleet-depot-sabotage','vault-send','vault-ibc-transfer')) THEN
        RAISE EXCEPTION 'cannot remove depot controls while activation or queue history exists';
    END IF;
END $$;
DROP FUNCTION
    signer.tx_fleet_depot_update_listing(varchar,varchar,numeric,numeric,numeric,numeric),
    signer.tx_substation_fleet_depot_connect(varchar,varchar,varchar),
    signer.tx_substation_fleet_depot_disconnect(varchar,varchar,varchar),
    signer.tx_fleet_depot_buy(varchar,varchar,numeric,varchar,numeric,varchar,numeric),
    signer.tx_fleet_depot_import(varchar,varchar,numeric,varchar,numeric,varchar,numeric),
    signer.tx_fleet_depot_sell(varchar,varchar,varchar,varchar,numeric,numeric,varchar,varchar),
    signer.tx_fleet_depot_sabotage(varchar,varchar,numeric),
    signer.tx_vault_send(varchar,varchar,varchar,numeric,varchar),
    signer.tx_vault_ibc_transfer(varchar,varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,varchar);
DROP FUNCTION
    signer.v024_depot_check(signer.tx,varchar,boolean),
    signer.v024_ship_check(text,int,text,int,text),
    signer.v024_sell_header(text,bigint),
    signer.v024_sale_available(view.fleet_depot,view.fleet_depot_listing,numeric),
    signer.v024_sell_receipt(text,text,int,text,text,text),
    signer.v024_vault_check(signer.tx,varchar),
    signer.v024_vault_source(varchar),
    signer.v024_vault_funded(text,text,numeric),
    signer.v024_depot_uint(text,boolean);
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

COMMIT;
