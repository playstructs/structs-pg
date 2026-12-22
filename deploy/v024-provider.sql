-- Deploy structs-pg:v024-provider to pg
BEGIN;
SET LOCAL lock_timeout='5s';

-- The v0.23 writer omits all five columns. Missing accounting stays unknown
-- until an authoritative v0.24 snapshot or compact ledger event arrives.
ALTER TABLE structs.provider
    ADD COLUMN rate_capacity NUMERIC NOT NULL DEFAULT 1
        CHECK (rate_capacity BETWEEN 1 AND 18446744073709551615 AND rate_capacity=trunc(rate_capacity)),
    ADD COLUMN closing BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN collateral_reserve NUMERIC,
    ADD COLUMN pending_earnings NUMERIC,
    ADD COLUMN reserve_set_aside BOOLEAN NOT NULL DEFAULT FALSE,
    ADD CONSTRAINT provider_ledger_valid CHECK (
        (collateral_reserve IS NULL AND pending_earnings IS NULL AND NOT reserve_set_aside)
        OR (collateral_reserve IS NOT NULL AND pending_earnings IS NOT NULL
            AND collateral_reserve >= 0 AND scale(collateral_reserve) <= 18
            AND pending_earnings >= 0 AND pending_earnings=trunc(pending_earnings)
            AND ceil(collateral_reserve) + pending_earnings <=
                115792089237316195423570985008687907853269984665640564039457584007913129639935)
    );
COMMENT ON COLUMN structs.provider.rate_capacity IS 'Milliwatts per rate payment per block. Legacy increments are 1 mW.';
COMMENT ON COLUMN structs.provider.collateral_reserve IS 'Exact aggregate reserve. Protect its ceiling in base units. NULL until first accounting evidence.';

ALTER TABLE structs.api_leaderboard_provider
    ADD COLUMN rate_capacity NUMERIC NOT NULL DEFAULT 1
        CHECK (rate_capacity BETWEEN 1 AND 18446744073709551615 AND rate_capacity=trunc(rate_capacity)),
    ADD COLUMN closing BOOLEAN NOT NULL DEFAULT FALSE,
    ADD COLUMN reserve_set_aside BOOLEAN NOT NULL DEFAULT FALSE;

-- Compare prices only within a denomination. Distinct integral prices with
-- uint64 denominators differ by at least 1/(2^64-1)^2. Keep 40 digits for
-- ordering, and retain the original numerator/increment for whole-unit quotes.
CREATE VIEW structs.provider_offer AS
    SELECT p.*, p.rate_amount::NUMERIC(120,40) / p.rate_capacity AS rate_per_mw
    FROM structs.provider p
    WHERE p.access_policy IN ('openMarket','guildMarket')
      AND NOT p.closing AND NOT p.reserve_set_aside;

-- The historical GRASS notification uses to_jsonb(NEW). Keep the old wire
-- shape for v0.23, including while only the schema has been installed.
CREATE OR REPLACE FUNCTION structs.provider_notify() RETURNS trigger AS
$BODY$
DECLARE
    payload JSONB := to_jsonb(NEW);
BEGIN
    IF NEW.collateral_reserve IS NULL THEN
        payload := payload - ARRAY['rate_capacity','closing','collateral_reserve','pending_earnings','reserve_set_aside'];
    END IF;
    PERFORM pg_notify('grass', (payload || jsonb_build_object('subject',
        'structs.provider.' || NEW.substation_id || '.' || NEW.id, 'category', 'provider'))::TEXT);
    RETURN NEW;
END
$BODY$ LANGUAGE plpgsql VOLATILE SECURITY DEFINER COST 100;

CREATE TABLE structs.sweep_incomplete (
    chain_id TEXT NOT NULL,
    height BIGINT NOT NULL CHECK (height>0),
    phase SMALLINT NOT NULL CHECK (phase BETWEEN 0 AND 3),
    tx_index INTEGER NOT NULL CHECK (tx_index>=-1),
    msg_index INTEGER NOT NULL CHECK (msg_index>=-1),
    event_index INTEGER NOT NULL CHECK (event_index>=0),
    operation TEXT NOT NULL,
    source TEXT NOT NULL CHECK (source<>''),
    destination TEXT NOT NULL CHECK (destination<>''),
    provider_id TEXT,
    CHECK ((operation IN ('register','rotate','revoke') AND provider_id IS NULL)
        OR (operation IN ('withdraw','delete','recover') AND provider_id IS NOT NULL AND provider_id<>'')),
    PRIMARY KEY (chain_id,height,phase,tx_index,event_index)
);
CREATE INDEX sweep_incomplete_source_idx ON structs.sweep_incomplete (source,height);
CREATE INDEX sweep_incomplete_provider_idx ON structs.sweep_incomplete (provider_id,height) WHERE provider_id IS NOT NULL;

-- Compact ledger checkpoints do not repeat the commercial terms. Keep
-- verification bounded by the active provider count, even after many blocks.
CREATE INDEX v024_provider_snapshot_idx ON sync_state.v024_event
    (chain_id,(payload->'provider'->>'id'),block_height DESC,phase DESC,tx_index DESC,event_index DESC)
    WHERE event_type='structs.structs.EventProvider';

-- A recovery outlives its offering and its two pools can need separate sweeps.
CREATE TABLE structs.provider_recovery (
    provider_id TEXT PRIMARY KEY CHECK (provider_id<>''),
    owner_id TEXT NOT NULL CHECK (owner_id<>''),
    rate_denom TEXT NOT NULL,
    collateral_address TEXT NOT NULL CHECK (collateral_address<>''),
    earnings_address TEXT NOT NULL CHECK (earnings_address<>''),
    deleted_height BIGINT NOT NULL CHECK (deleted_height>0)
);
CREATE INDEX provider_recovery_owner_idx ON structs.provider_recovery (owner_id);

-- ICS-20 packet and callback evidence. Core events are independent of packet
-- success. A refund requires a successful transfer callback. Balance changes
-- are booked solely by the existing bank ledger.
CREATE TABLE structs.ibc_packet_event (
    chain_id TEXT NOT NULL,
    height BIGINT NOT NULL CHECK (height>0),
    tx_index INTEGER NOT NULL CHECK (tx_index>=0),
    msg_index INTEGER NOT NULL CHECK (msg_index>=-1),
    event_index INTEGER NOT NULL CHECK (event_index>=0),
    source_port TEXT NOT NULL CHECK (source_port<>''),
    source_channel TEXT NOT NULL CHECK (source_channel<>''),
    sequence NUMERIC NOT NULL CHECK (sequence BETWEEN 1 AND 18446744073709551615 AND sequence=trunc(sequence)),
    destination_port TEXT NOT NULL,
    destination_channel TEXT NOT NULL,
    timeout_height TEXT NOT NULL,
    timeout_timestamp NUMERIC NOT NULL CHECK (timeout_timestamp BETWEEN 0 AND 18446744073709551615 AND timeout_timestamp=trunc(timeout_timestamp)),
    packet_data BYTEA,
    kind TEXT NOT NULL CHECK (kind IN ('send_packet','recv_packet','acknowledge_packet','timeout_packet')),
    ack_success BOOLEAN,
    ack_error TEXT,
    refunded BOOLEAN,
    block_time TIMESTAMPTZ NOT NULL,
    ledger_event_index INTEGER CHECK (ledger_event_index>=0),
    local_denom TEXT,
    local_address TEXT CHECK (local_address<>''),
    local_amount NUMERIC CHECK (local_amount>0 AND local_amount=trunc(local_amount) AND local_amount<1e78),
    remote_address TEXT,
    CHECK (num_nonnulls(ledger_event_index,local_denom,local_address,local_amount) IN (0,4)),
    PRIMARY KEY (chain_id,height,tx_index,event_index)
);
CREATE INDEX ibc_packet_event_packet_idx ON structs.ibc_packet_event
    (chain_id,source_channel,sequence,height,tx_index,event_index);
-- One ICS-20 transfer can settle only one packet. The amount and local
-- owner come from the callback so verification can compare both to the
-- bank ledger even when the original outbound packet predates the mirror.
CREATE UNIQUE INDEX ibc_packet_ledger_leg_idx ON structs.ibc_packet_event
    (chain_id,height,tx_index,ledger_event_index) WHERE ledger_event_index IS NOT NULL;
-- Keep unresolved movements cheap to enumerate. Successful
-- acknowledgements and rejected receives never require another local leg.
CREATE INDEX ibc_unmatched_movement_idx ON structs.ibc_packet_event (chain_id,height,kind)
    WHERE ledger_event_index IS NULL AND
        (kind='send_packet' OR (kind='recv_packet' AND ack_success) OR refunded);
COMMENT ON COLUMN structs.ibc_packet_event.ack_error IS 'Callback text. Values starting with !structs:base64! encode original bytes after the prefix, including literal prefix collisions.';
COMMENT ON COLUMN structs.ibc_packet_event.refunded IS 'NULL without a transfer callback. TRUE only on completed ICS-20 error acknowledgement or timeout.';
COMMENT ON COLUMN structs.ibc_packet_event.ledger_event_index IS 'Encoded local bank leg. NULL for a receipt without a matched token movement.';

-- The bank ledger remains authoritative for amount, address, denomination and
-- direction. A timeout callback omits the remote recipient. Recover it from
-- the original outbound packet when available, never from an inbound sequence.
CREATE VIEW view.ibc_ledger AS
SELECT l.time,l.chain_id,l.block_height,l.tx_index,l.event_index,l.address,l.counterparty,
       l.denom,l.amount_p,l.direction,l.action,p.msg_index,p.event_index AS packet_event_index,
       p.kind,p.source_port,p.source_channel,p.destination_port,p.destination_channel,p.sequence,
       coalesce(p.remote_address,original.remote_address) AS remote_address,
       p.timeout_height,p.timeout_timestamp,
       coalesce(outcome.kind,p.kind) AS latest_event,
       coalesce(outcome.ack_success,p.ack_success) AS ack_success,
       coalesce(outcome.ack_error,p.ack_error) AS ack_error,
       coalesce(outcome.refunded,p.refunded) AS refunded
FROM structs.ibc_packet_event p
JOIN structs.ledger l ON l.time=p.block_time AND l.chain_id=p.chain_id AND l.block_height=p.height
  AND l.tx_index=p.tx_index AND l.msg_index=-1 AND l.event_index=p.ledger_event_index AND l.denom=p.local_denom
LEFT JOIN structs.ibc_packet_event original ON p.kind IN ('acknowledge_packet','timeout_packet')
  AND original.kind='send_packet' AND original.chain_id=p.chain_id
  AND original.source_channel=p.source_channel AND original.sequence=p.sequence
LEFT JOIN structs.ibc_packet_event outcome ON p.kind='send_packet'
  AND outcome.kind IN ('acknowledge_packet','timeout_packet') AND outcome.chain_id=p.chain_id
  AND outcome.source_channel=p.source_channel AND outcome.sequence=p.sequence;
GRANT SELECT ON view.ibc_ledger TO structs_webapp,structs_indexer;

GRANT SELECT,INSERT ON structs.sweep_incomplete,structs.ibc_packet_event TO structs_indexer;
GRANT SELECT,INSERT,DELETE ON structs.provider_recovery TO structs_indexer;
GRANT SELECT ON structs.provider_offer TO structs_indexer;
GRANT SELECT ON structs.sweep_incomplete,structs.ibc_packet_event,structs.provider_recovery,structs.provider_offer TO structs_webapp;
COMMIT;
