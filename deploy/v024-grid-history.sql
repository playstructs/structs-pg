-- Deploy structs-pg:v024-grid-history to pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- The genesis allocation had no destination. The v0.17 keeper removed
-- its orphan capacity key. Neither receipt belongs to a game object.
-- Only acknowledge warnings corroborated by the canonical block and
-- the raw mirror. Preserve the original log, event and block counts.
WITH known(height,ordinal,hash,record,mode) AS (
    VALUES (1,1179,'42D10A3B589218FE043F5EE26FB9ACE9032FAF8F0D5D3BEBEB15E7BA34F63EEF',
            '{"attributeId":"2-","value":"840000"}','BeginBlock'),
           (867678,2,'C52A5967418561A2CDF54FA2075F1F623DB70A843FDF8EA6EA5A3E67A7C0A9B7',
            '{"attributeId":"2-","value":"0"}',NULL)
)
UPDATE sync_state.handler_error_log h
SET resolved_at=now(), resolved_by='v024-grid-history'
FROM known k
JOIN sync_state.block_log b ON b.chain_id='structstestnet-111' AND b.height=k.height AND b.block_hash=k.hash
JOIN sync_state.raw_blocks r ON (r.chain_id,r.height,r.block_hash,r.block_time)=
                                 (b.chain_id,b.height,b.block_hash,b.block_time)
WHERE h.chain_id=b.chain_id AND h.height=k.height AND h.event_index=k.ordinal
  AND h.tx_index IS NULL AND h.msg_index IS NULL AND h.severity='warn'
  AND h.resolved_at IS NULL AND h.resolved_by IS NULL
  AND h.composite_key='structs.structs.EventGrid.gridRecord'
  AND h.payload=k.record::jsonb
  AND h.error='skip with warn: grid: attributeId "2-": attributeId missing one or more dash-separated parts'
  AND (SELECT count(*)=1 AND min(e.event_type)='structs.structs.EventGrid'
       FROM sync_state.raw_events e WHERE e.chain_id=b.chain_id AND e.height=b.height
         AND e.tx_index IS NULL AND e.event_index=k.ordinal)
  AND (SELECT count(*)=CASE WHEN k.mode IS NULL THEN 1 ELSE 2 END
          AND count(*) FILTER (WHERE a.key='gridRecord' AND a.value=k.record AND a.composite_key=h.composite_key)=1
          AND count(*) FILTER (WHERE a.key='mode' AND a.value=k.mode)=CASE WHEN k.mode IS NULL THEN 0 ELSE 1 END
       FROM sync_state.raw_attributes a WHERE a.chain_id=b.chain_id AND a.height=b.height
         AND a.tx_index IS NULL AND a.event_index=k.ordinal);
COMMIT;
