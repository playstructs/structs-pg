-- Verify structs-pg:v024-grid-history on pg
BEGIN;
DO $$
BEGIN
    IF EXISTS (
        SELECT FROM sync_state.handler_error_log h
        WHERE h.resolved_by='v024-grid-history' AND (
            h.resolved_at IS NULL OR h.chain_id<>'structstestnet-111' OR h.severity<>'warn'
            OR h.composite_key<>'structs.structs.EventGrid.gridRecord'
            OR h.tx_index IS NOT NULL OR h.msg_index IS NOT NULL
            OR ( (height=1 AND event_index=1179 AND payload='{"attributeId":"2-","value":"840000"}')
              OR (height=867678 AND event_index=2 AND payload='{"attributeId":"2-","value":"0"}') ) IS NOT TRUE)
    ) THEN
        RAISE EXCEPTION 'unexpected grid warning resolution';
    END IF;
END $$;
ROLLBACK;
