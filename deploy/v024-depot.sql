-- Deploy structs-pg:v024-depot to pg
BEGIN;
SET LOCAL lock_timeout = '5s';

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
                  WHEN 'fleetDepot' THEN '12'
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
                WHEN 12 THEN 'fleetDepot'
                ELSE null
                END)::structs.object_type;
        END
    $BODY$
    LANGUAGE plpgsql IMMUTABLE COST 100;

-- Reuse the unique vault identity across all custody classes. Neither
-- asset_owner nor owner_reactor_diversity accepts a restricted depot.
ALTER TABLE structs.vault DROP CONSTRAINT vault_owner_id_check,
    ADD CONSTRAINT vault_owner_id_check CHECK (owner_id ~ '^([01]|12)-[1-9][0-9]*$');
CREATE INDEX vault_depot_owner_idx ON structs.vault(owner_id) WHERE owner_id LIKE '12-%';

-- location_list_end already exists. EventPlanet calls it locationListLast.
-- NULL distinguishes an unobserved legacy queue from a known empty queue.
ALTER TABLE structs.planet
    ADD COLUMN location_list_count NUMERIC CHECK (location_list_count BETWEEN 0 AND 18446744073709551615 AND location_list_count=trunc(location_list_count)),
    ADD COLUMN location_list_extra NUMERIC CHECK (location_list_extra BETWEEN 0 AND 18446744073709551615 AND location_list_extra=trunc(location_list_extra));

-- Existing view.planet keeps its positional contract. Clients can join
-- queue details without mistaking an unknown legacy count for zero.
CREATE VIEW view.planet_queue AS
SELECT id AS planet_id, location_list_start AS first_fleet_id,
       location_list_end AS last_fleet_id, location_list_count AS visitor_count,
       location_list_extra AS extra, mod(location_list_extra + 1,18446744073709551616) AS capacity
FROM structs.planet;
GRANT SELECT ON view.planet_queue TO structs_indexer, structs_webapp;

CREATE TABLE structs.fleet_depot (
    id VARCHAR PRIMARY KEY REFERENCES structs.vault(owner_id) DEFERRABLE INITIALLY DEFERRED,
    guild_id VARCHAR NOT NULL UNIQUE CHECK (guild_id ~ '^0-[1-9][0-9]*$'),
    denom TEXT NOT NULL CHECK (denom='uguild.' || guild_id),
    substation_id VARCHAR CHECK (substation_id ~ '^4-[1-9][0-9]*$'),
    CHECK (id='12-' || substr(guild_id,3))
);
CREATE INDEX fleet_depot_station_idx ON structs.fleet_depot (substation_id,id)
    WHERE substation_id IS NOT NULL;

-- Only an explicit exception (e.g. an exported skippedFleetDepotGuilds
-- entry) can confirm a skip. Absence from an event stream is not evidence.
CREATE TABLE structs.fleet_depot_skipped (
    guild_id VARCHAR PRIMARY KEY CHECK (guild_id ~ '^0-[1-9][0-9]*$'),
    chain_id TEXT NOT NULL, block_height BIGINT NOT NULL,
    evidence TEXT NOT NULL CHECK (evidence <> '')
);

CREATE TABLE structs.fleet_depot_listing (
    depot_id VARCHAR REFERENCES structs.fleet_depot(id),
    type_id SMALLINT CHECK (type_id BETWEEN 2 AND 13),
    bid NUMERIC NOT NULL CHECK (bid BETWEEN 0 AND 18446744073709551615 AND bid=trunc(bid)),
    ask NUMERIC NOT NULL CHECK (ask BETWEEN 0 AND 18446744073709551615 AND ask=trunc(ask)),
    maximum NUMERIC NOT NULL CHECK (maximum BETWEEN 0 AND 18446744073709551615 AND maximum=trunc(maximum)),
    -- A lower intake maximum never removes existing inventory.
    stock NUMERIC NOT NULL CHECK (stock BETWEEN 0 AND 18446744073709551615 AND stock=trunc(stock)),
    PRIMARY KEY (depot_id,type_id)
);

-- Preserve exact RPC coordinates. Raw event mirroring is optional.
CREATE TABLE structs.fleet_depot_receipt (
    chain_id TEXT NOT NULL, block_height BIGINT NOT NULL, phase SMALLINT NOT NULL,
    tx_index INTEGER NOT NULL, msg_index INTEGER NOT NULL, event_index INTEGER NOT NULL,
    block_time TIMESTAMPTZ NOT NULL,
    action TEXT NOT NULL CHECK (action IN ('snapshot','listing','connection','treasury','shipIn','shipOut','import','sabotage')),
    depot_id VARCHAR NOT NULL REFERENCES structs.fleet_depot(id) DEFERRABLE INITIALLY DEFERRED,
    receiver_depot_id VARCHAR REFERENCES structs.fleet_depot(id) DEFERRABLE INITIALLY DEFERRED,
    struct_id VARCHAR,
    detail JSONB NOT NULL CHECK (jsonb_typeof(detail)='object'),
    payment_event_index INTEGER CHECK (payment_event_index>=0 AND payment_event_index<>event_index),
    CHECK ((payment_event_index IS NOT NULL)=(action IN ('shipIn','shipOut','import'))),
    CHECK (payment_event_index IS NULL OR (phase=2 AND tx_index>=0)),
    PRIMARY KEY (chain_id,block_height,phase,tx_index,event_index)
);
COMMENT ON COLUMN structs.fleet_depot_receipt.payment_event_index IS
    'Original SDK transfer ordinal in this transaction. Ledger debit and credit use 8*i and 8*i+1.';
CREATE UNIQUE INDEX fleet_depot_receipt_payment_idx
    ON structs.fleet_depot_receipt (chain_id,block_height,tx_index,payment_event_index)
    WHERE payment_event_index IS NOT NULL;
CREATE INDEX fleet_depot_receipt_source_idx ON structs.fleet_depot_receipt (depot_id,block_height);
CREATE INDEX fleet_depot_receipt_receiver_idx ON structs.fleet_depot_receipt (receiver_depot_id,block_height)
    WHERE receiver_depot_id IS NOT NULL;
CREATE TABLE structs.struct_lifecycle (
    chain_id TEXT NOT NULL, block_height BIGINT NOT NULL, phase SMALLINT NOT NULL,
    tx_index INTEGER NOT NULL, msg_index INTEGER NOT NULL, event_index INTEGER NOT NULL,
    block_time TIMESTAMPTZ NOT NULL, struct_id VARCHAR NOT NULL,
    action TEXT NOT NULL CHECK (action IN ('status','delete','destroyed','shipIn','shipOut')),
    status NUMERIC CHECK (status BETWEEN 0 AND 18446744073709551615 AND status=trunc(status)),
    cause TEXT,
    detail JSONB NOT NULL CHECK (jsonb_typeof(detail)='object'),
    PRIMARY KEY (chain_id,block_height,phase,tx_index,event_index),
    CHECK ((action='destroyed')=(cause IS NOT NULL)),
    CHECK ((action IN ('status','shipIn','shipOut'))=(status IS NOT NULL))
);
CREATE INDEX struct_lifecycle_hull_idx ON structs.struct_lifecycle
    (struct_id,block_height,phase,tx_index,event_index);

-- The opening receipt outlives work_opening, which disappears on build
-- completion. Only a new build allocates an ID. Replaced/restarted jobs do not.
CREATE INDEX v024_build_created_idx ON sync_state.v024_event
    (chain_id, (payload#>>'{job,objectId}'), block_height)
    WHERE event_type='structs.structs.EventWork' AND payload->>'action'='opened'
      AND payload#>>'{job,category}'='build';

-- Stored primary capacity is an upper bound. Only the keeper can price
-- unreconciled stake, diversity and generator contributions. A connection
-- contributes its stored share only while the owning substation exists.
CREATE VIEW view.player_power_v024 AS
SELECT p.player_id,p.planet_id,p.fleet_id,p.structs_load_p,p.total_load_p,
       c.connected_p,p.capacity_p+c.connected_p AS capacity_limit_p,
       CASE WHEN p.structs_load_p<25000 THEN false
            WHEN p.capacity_p+c.connected_p<p.total_load_p THEN false
            WHEN c.connected_p>=p.total_load_p THEN true
            ELSE NULL END AS online
FROM view.player p
LEFT JOIN structs.substation s ON s.id=p.substation_id
CROSS JOIN LATERAL (
    SELECT CASE WHEN s.id IS NULL THEN 0 ELSE p.connection_capacity_p END AS connected_p
) c;
COMMENT ON COLUMN view.player_power_v024.online IS
    'NULL when usable primary power must be checked by the chain. capacity_limit_p includes unverified primary supply.';

-- Assignment is durable even if its target disappears or its defender
-- leaves range. Attack-specific blocking and counter rules still apply.
CREATE VIEW view.struct_defender_v024 AS
SELECT a.defending_struct_id, a.protected_struct_id, a.is_planetary,
       r.in_range,
       eligible.candidate AND p.online AS ready,
       eligible.candidate AND p.online IS DISTINCT FROM FALSE AS estimated_ready,
       p.online IS NOT NULL AS power_checked
FROM structs.struct_defender a
LEFT JOIN structs.struct d ON d.id=a.defending_struct_id
LEFT JOIN structs.struct t ON t.id=a.protected_struct_id
LEFT JOIN structs.struct_type dt ON dt.id=d.type
LEFT JOIN view.struct_status st ON st.struct_id=d.id
LEFT JOIN view.player_power_v024 p ON p.player_id=d.owner
LEFT JOIN structs.fleet df ON df.id=d.location_id
LEFT JOIN structs.fleet tf ON tf.id=t.location_id
CROSS JOIN LATERAL (
    SELECT COALESCE(
        d.location_id=t.location_id
        OR (d.location_type='fleet' AND t.location_type='planet' AND df.location_id=t.location_id)
        OR (d.location_type='planet' AND t.location_type='fleet' AND tf.location_id=d.location_id),
        FALSE) AS in_range
) r
CROSS JOIN LATERAL (
    SELECT COALESCE(r.in_range AND d.id<>t.id AND NOT d.is_destroyed AND NOT t.is_destroyed
        AND dt.can_defend AND st.online AND p.player_id IS NOT NULL, FALSE) AS candidate
) eligible;
COMMENT ON COLUMN view.struct_defender_v024.ready IS
    'NULL for an otherwise eligible defender whose live power has not been verified.';

-- All figures are in base units. Recalculate from live grid and inventory,
-- since ordinary bank and substation changes need no depot-specific event.
CREATE VIEW view.fleet_depot AS
SELECT d.id, d.guild_id, d.denom, d.substation_id, v.address AS vault_address,
       COALESCE(s.deletion_pending,FALSE) AS closing,
       power.supply, usage.draw,
       CASE WHEN usage.draw IS NOT NULL THEN GREATEST(usage.draw-power.supply,0) END AS shortage,
       COALESCE(i.balance,0) AS balance,
       CASE WHEN v.account_created THEN LEAST(COALESCE(i.balance,0),18446744073709551615) END AS spendable
FROM structs.fleet_depot d
JOIN structs.vault v ON v.owner_id=d.id
LEFT JOIN structs.substation s ON s.id=d.substation_id
LEFT JOIN structs.grid g ON g.id='6-' || d.substation_id
LEFT JOIN structs.api_inventory i ON i.owner_type='address' AND i.owner_id=v.address AND i.denom=d.denom
CROSS JOIN LATERAL (
    SELECT CASE WHEN s.id IS NULL OR s.deletion_pending THEN 0 ELSE COALESCE(g.val,0) END AS supply
) power
CROSS JOIN LATERAL (
    SELECT CASE WHEN count(t.passive_draw_p)=12 AND min(t.passive_draw_p)>0
                THEN SUM(l.stock * t.passive_draw_p * 4) END AS draw
      FROM structs.fleet_depot_listing l
      JOIN structs.struct_type t ON t.id=l.type_id WHERE l.depot_id=d.id
) usage;
COMMENT ON COLUMN view.fleet_depot.spendable IS
    'NULL means an adopted or unknown account may vest. Use the height-pinned chain quote before spending.';

CREATE VIEW view.fleet_depot_listing AS
SELECT l.*, 4*t.passive_draw_p AS unit_draw,
       CASE WHEN d.draw IS NULL THEN NULL
            WHEN d.supply<=0 OR d.shortage>0 OR l.ask=0 THEN 0
            ELSE LEAST(l.stock,div(18446744073709551615,l.ask)) END AS ask_quantity,
       CASE WHEN d.draw IS NULL THEN NULL
            WHEN d.supply<=0 OR d.shortage>0 OR l.bid=0 OR l.stock>=l.maximum THEN 0
            WHEN d.spendable IS NULL THEN NULL
            ELSE LEAST(l.maximum-l.stock,div(d.supply-d.draw,4*t.passive_draw_p),div(d.spendable,l.bid)) END AS bid_quantity
FROM structs.fleet_depot_listing l
JOIN view.fleet_depot d ON d.id=l.depot_id
JOIN structs.struct_type t ON t.id=l.type_id;

-- Required for the H-only permission cleanup and immediate sale retirement.
-- The v0.23 writer already requires these grants for its other operations.
GRANT SELECT, INSERT, UPDATE, DELETE ON structs.permission, structs.permission_guild_rank,
    structs.struct, structs.struct_attribute, structs.struct_defender,
    structs.player_object, structs.planet TO structs_indexer;
GRANT SELECT ON structs.fleet, structs.struct_type TO structs_indexer;
GRANT SELECT, INSERT, UPDATE ON structs.fleet_depot, structs.fleet_depot_listing, structs.fleet_depot_skipped TO structs_indexer;
GRANT SELECT, INSERT ON structs.fleet_depot_receipt, structs.struct_lifecycle TO structs_indexer;
GRANT SELECT ON view.fleet_depot, view.fleet_depot_listing, view.struct_defender_v024, view.player_power_v024 TO structs_indexer, structs_webapp;
GRANT SELECT ON structs.fleet_depot_receipt, structs.struct_lifecycle TO structs_webapp;
COMMIT;
