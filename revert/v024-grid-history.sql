-- Revert structs-pg:v024-grid-history from pg
BEGIN;
SET LOCAL lock_timeout='5s';
UPDATE sync_state.handler_error_log SET resolved_at=NULL,resolved_by=NULL
WHERE chain_id='structstestnet-111' AND resolved_by='v024-grid-history'
  AND composite_key='structs.structs.EventGrid.gridRecord' AND severity='warn'
  AND tx_index IS NULL AND msg_index IS NULL
  AND ((height=1 AND event_index=1179 AND payload='{"attributeId":"2-","value":"840000"}')
    OR (height=867678 AND event_index=2 AND payload='{"attributeId":"2-","value":"0"}'));
COMMIT;
