-- Revert structs-pg:v024-depot from pg
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
    IF EXISTS (SELECT FROM structs.vault WHERE owner_id LIKE '12-%')
       OR EXISTS (SELECT FROM structs.struct_lifecycle)
       OR EXISTS (SELECT FROM structs.fleet_depot_skipped)
       OR EXISTS (SELECT FROM structs.fleet_depot_receipt) THEN
        RAISE EXCEPTION 'Cannot discard indexed depot or lifecycle evidence. Restore the last pre-upgrade backup.';
    END IF;
END $$;

-- Preserve the base-table grants needed by v0.23 ingestion.
DROP VIEW view.fleet_depot_listing, view.fleet_depot, view.struct_defender_v024;
DROP VIEW view.player_power_v024;
DROP VIEW view.planet_queue;
DROP TABLE structs.fleet_depot_skipped;
DROP TABLE structs.fleet_depot_listing, structs.fleet_depot, structs.fleet_depot_receipt, structs.struct_lifecycle;
ALTER TABLE structs.planet DROP COLUMN location_list_count, DROP COLUMN location_list_extra;
DROP INDEX sync_state.v024_build_created_idx;
DROP INDEX structs.vault_depot_owner_idx;
ALTER TABLE structs.vault DROP CONSTRAINT vault_owner_id_check,
    ADD CONSTRAINT vault_owner_id_check CHECK (owner_id ~ '^[01]-[1-9][0-9]*$');

    CREATE OR REPLACE FUNCTION structs.GET_OBJECT_ID(object_type structs.object_type, index INTEGER) RETURNS CHARACTER VARYING AS
    $BODY$
    BEGIN
      RETURN (CASE object_type
                  WHEN 'guild' THEN '0'
                  WHEN 'player' THEN '1'
                  WHEN 'planet' THEN '2'
                  WHEN 'reactor' THEN '3'
                  WHEN 'substation' THEN '4'
                  WHEN 'struct' THEN '5'
                  WHEN 'allocation' THEN '6'
                  WHEN 'infusion' THEN '7'
                  WHEN 'address' THEN '8'
                  WHEN 'fleet' THEN '9'
                  WHEN 'provider' THEN '10'
                  WHEN 'agreement' THEN '11'
          END) || '-' || index;
    END;
    $BODY$
    LANGUAGE plpgsql IMMUTABLE COST 100;

    CREATE OR REPLACE FUNCTION structs.GET_OBJECT_TYPE(object_id INTEGER) RETURNS structs.object_type AS
    $BODY$
        BEGIN
           RETURN (CASE object_id
                WHEN 0 THEN 'guild'
                WHEN 1 THEN 'player'
                WHEN 2 THEN 'planet'
                WHEN 3 THEN 'reactor'
                WHEN 4 THEN 'substation'
                WHEN 5 THEN 'struct'
                WHEN 6 THEN 'allocation'
                WHEN 7 THEN 'infusion'
                WHEN 8 THEN 'address'
                WHEN 9 THEN 'fleet'
                WHEN 10 THEN 'provider'
                WHEN 11 THEN 'agreement'
                ELSE null
                END)::structs.object_type;
        END
    $BODY$
    LANGUAGE plpgsql IMMUTABLE COST 100;

COMMIT;
