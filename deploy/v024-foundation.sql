-- Deploy structs-pg:v024-foundation to pg
BEGIN;
SET LOCAL lock_timeout = '5s';

-- A new enum label can only be used after commit. Keep this a separate
-- change from v024-depot. The prior writer has no reason to emit this value.
ALTER TYPE structs.object_type ADD VALUE IF NOT EXISTS 'fleetDepot';

-- The v022 coverage row and its conflict target are still owned by the old
-- economy writer. Never manufacture newer coverage from that cursor.
CREATE TABLE sync_state.v024_contract (
    chain_id text PRIMARY KEY CHECK (chain_id='structstestnet-111'),
    activation_height bigint NOT NULL CHECK (activation_height=4796000),
    activation_hash text NOT NULL CHECK (activation_hash ~ '^[0-9A-F]{64}$'),
    last_height bigint NOT NULL CHECK (last_height>=activation_height),
    last_block_hash text NOT NULL CHECK (last_block_hash ~ '^[0-9A-F]{64}$'),
    CHECK (last_height<>activation_height OR last_block_hash=activation_hash)
);
CREATE TABLE sync_state.v024_event (
    chain_id text NOT NULL,
    block_height bigint NOT NULL,
    block_hash text NOT NULL CHECK (block_hash ~ '^[0-9A-F]{64}$'),
    block_time timestamptz NOT NULL,
    phase smallint NOT NULL CHECK (phase BETWEEN 0 AND 3),
    tx_index integer NOT NULL,
    msg_index integer NOT NULL,
    event_index integer NOT NULL CHECK (event_index >= 0),
    event_type text NOT NULL,
    payload jsonb NOT NULL CHECK (jsonb_typeof(payload)='object'),
    PRIMARY KEY(chain_id,block_height,phase,tx_index,event_index)
);
CREATE INDEX v024_event_type_height ON sync_state.v024_event(event_type,block_height);
REVOKE ALL ON sync_state.v024_contract, sync_state.v024_event FROM PUBLIC, structs_webapp;
GRANT SELECT, INSERT, UPDATE ON sync_state.v024_contract TO structs_indexer;
GRANT SELECT, INSERT ON sync_state.v024_event TO structs_indexer;
COMMIT;
