-- Revert structs-pg:v024-provider from pg
BEGIN;
SET LOCAL lock_timeout='5s';
DO $$
BEGIN
    IF EXISTS (SELECT FROM structs.provider WHERE collateral_reserve IS NOT NULL OR closing OR rate_capacity<>1)
       OR EXISTS (SELECT FROM structs.provider_recovery)
       OR EXISTS (SELECT FROM structs.sweep_incomplete)
       OR EXISTS (SELECT FROM structs.ibc_packet_event)
       OR EXISTS (SELECT FROM sync_state.economy_event_position WHERE family='provider') THEN
        RAISE EXCEPTION 'v0.24 settlement evidence exists. Restore a pre-activation checkpoint before reverting.';
    END IF;
END
$$;
DROP INDEX sync_state.v024_provider_snapshot_idx;
DROP VIEW view.ibc_ledger;
DROP TABLE structs.ibc_packet_event,structs.provider_recovery,structs.sweep_incomplete;
DROP VIEW structs.provider_offer;
CREATE OR REPLACE FUNCTION structs.provider_notify() RETURNS trigger AS
$BODY$
DECLARE
    payload TEXT;
BEGIN
    payload := (to_jsonb(NEW) || jsonb_build_object('subject','structs.provider.' || NEW.substation_id || '.' || NEW.id, 'category', 'provider'))::TEXT;
    PERFORM pg_notify('grass', payload);
    RETURN NEW;
END
$BODY$ LANGUAGE plpgsql VOLATILE SECURITY DEFINER COST 100;
ALTER TABLE structs.api_leaderboard_provider
    DROP COLUMN rate_capacity, DROP COLUMN closing, DROP COLUMN reserve_set_aside;
ALTER TABLE structs.provider
    DROP CONSTRAINT provider_ledger_valid,
    DROP COLUMN rate_capacity, DROP COLUMN closing, DROP COLUMN collateral_reserve,
    DROP COLUMN pending_earnings, DROP COLUMN reserve_set_aside;
COMMIT;
