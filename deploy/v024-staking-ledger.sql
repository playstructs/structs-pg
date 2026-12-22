-- Deploy structs-pg:v024-staking-ledger to pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;

-- Only the delegator's native cash leg against a validator identifies a
-- staking receipt. Reactor infusions, synthetic claims, ordinary transfers
-- and pool-to-pool movements must never generate another movement here.
-- Keep unresolved receipts visible even on installations without raw data.
CREATE VIEW sync_state.staking_ledger_gaps AS
WITH native AS MATERIALIZED (
    SELECT chain_id,block_height,time,tx_index,msg_index,event_index,
           CASE WHEN address LIKE 'STRUCTS1%' AND address=upper(address) THEN lower(address) ELSE address END AS address,
           CASE WHEN counterparty LIKE 'STRUCTS%' AND counterparty=upper(counterparty)
                THEN lower(counterparty) ELSE counterparty END AS counterparty,
           denom,amount_p,action,direction
    FROM structs.ledger
    WHERE action IN ('infused','defusion_completed') AND denom='ualpha'
)
SELECT d.chain_id,d.block_height,d.time,d.tx_index,d.msg_index,
       d.event_index/8*8+3 AS event_index,d.address,d.counterparty,d.denom,d.amount_p,d.action,
       d.event_index AS source_event_index
FROM native d
WHERE d.counterparty LIKE 'structsvaloper1%'
  AND ((d.action='infused' AND d.direction='debit')
    OR (d.action='defusion_completed' AND d.direction='credit'))
  AND NOT EXISTS (
      SELECT FROM native p
      WHERE (p.time,p.chain_id,p.tx_index,p.msg_index,p.event_index,p.denom)=
            (d.time,d.chain_id,d.tx_index,d.msg_index,d.event_index/8*8+3,d.denom)
        AND p.block_height=d.block_height AND p.action=d.action
        AND p.counterparty=d.address AND p.amount_p=d.amount_p
        AND p.direction<>d.direction
        AND (p.address='structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt'
          OR (d.action='infused' AND p.address='structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl'))
  );

-- Use the chain/height indexes to read only blocks with a missing leg.
-- Match the archived block to the canonical hash and the original staking
-- receipt to its ledger row. Raw finalize events store a NULL transaction.
CREATE VIEW sync_state.staking_ledger_evidence AS
SELECT g.*,e.pool
FROM sync_state.staking_ledger_gaps g
CROSS JOIN LATERAL (
    SELECT tx.raw_json
    FROM sync_state.block_log b
    JOIN sync_state.raw_blocks r USING (chain_id,height,block_hash,block_time)
    LEFT JOIN sync_state.raw_tx_results tx ON tx.chain_id=b.chain_id AND tx.height=b.height
                                          AND tx.tx_index=g.tx_index
    WHERE b.chain_id=g.chain_id AND b.height=g.block_height AND b.block_time=g.time
      AND (g.tx_index=-1 OR tx.code=0)
    OFFSET 0 -- Keep all archive lookups parameterized by the gap's height.
) block
CROSS JOIN LATERAL (
    WITH normalized AS (
        SELECT a.event_index AS idx,min(split_part(a.composite_key,'.',1)) AS kind,
               jsonb_object_agg(a.key,CASE WHEN a.key IN ('validator','delegator','spender','receiver')
                    AND a.value LIKE 'STRUCTS%' AND a.value=upper(a.value)
                    THEN lower(a.value) ELSE a.value END) AS attrs
        FROM sync_state.raw_attributes a
        WHERE a.chain_id=g.chain_id AND a.height=g.block_height
          AND a.tx_index IS NOT DISTINCT FROM nullif(g.tx_index,-1)
          AND a.event_index<=g.event_index/8
          AND split_part(a.composite_key,'.',1) IN
              ('coin_spent','coin_received','transfer','delegate','create_validator','complete_unbonding',
               'unbond','cancel_unbond','redelegate','complete_redelegation')
        GROUP BY a.event_index
        HAVING count(*)=count(DISTINCT a.key) AND count(DISTINCT split_part(a.composite_key,'.',1))=1
    ), events AS MATERIALIZED (
        -- raw_attributes retains the first occurrence of each key. The SDK
        -- appends one index per enclosing MsgExec to the ordered RPC event.
        -- If that evidence is absent, never infer a match across wrappers.
        SELECT n.*,path.authz
        FROM normalized n
        CROSS JOIN LATERAL (
            SELECT CASE WHEN n.attrs ? 'authz_msg_index' THEN ARRAY(
                SELECT a->>'value'
                FROM jsonb_array_elements(block.raw_json->'events'->n.idx->'attributes') WITH ORDINALITY AS r(a,ord)
                WHERE a->>'key'='authz_msg_index' ORDER BY ord
            ) END AS authz
            OFFSET 0
        ) path
        WHERE NOT (n.attrs ? 'authz_msg_index') OR path.authz[1]=n.attrs->>'authz_msg_index'
    ), receipt AS (
        SELECT * FROM events t
        WHERE t.idx=g.event_index/8 AND t.attrs->>'validator'=g.counterparty
          AND t.attrs->>'amount'=trim_scale(g.amount_p)::text||'ualpha'
          AND (t.kind='create_validator' OR t.attrs->>'delegator'=g.address)
          AND ((g.action='infused' AND t.kind IN ('delegate','create_validator'))
            OR (g.action='defusion_completed' AND t.kind='complete_unbonding'))
    ), pairs AS (
        SELECT s.idx,
               CASE WHEN g.action='infused' THEN c.attrs->>'receiver' ELSE s.attrs->>'spender' END AS pool,
               CASE WHEN s.attrs->>'amount' ~ '^[1-9][0-9]{0,77}ualpha$'
                      AND s.attrs->>'amount'=c.attrs->>'amount'
                      AND CASE WHEN g.action='infused' THEN s.attrs->>'spender'
                               ELSE c.attrs->>'receiver' END=g.address
                      AND (t.kind<>'create_validator' OR c.attrs->>'receiver'='structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt')
                    THEN split_part(s.attrs->>'amount','ualpha',1)::numeric END AS units
        FROM receipt t
        JOIN events c ON c.kind='coin_received' AND c.idx<t.idx
        JOIN events s ON s.kind='coin_spent' AND s.idx=c.idx-1
        WHERE s.attrs->>'msg_index' IS NOT DISTINCT FROM t.attrs->>'msg_index'
          AND c.attrs->>'msg_index' IS NOT DISTINCT FROM t.attrs->>'msg_index'
          AND s.authz IS NOT DISTINCT FROM t.authz
          AND c.authz IS NOT DISTINCT FROM t.authz
          AND s.attrs->>'mode' IS NOT DISTINCT FROM t.attrs->>'mode'
          AND c.attrs->>'mode' IS NOT DISTINCT FROM t.attrs->>'mode'
          AND (g.action='defusion_completed' OR c.attrs->>'receiver' IN
              ('structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl','structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt'))
          -- Bank transfers already have both legs. Never reuse a pair
          -- from another staking operation in the same message.
          AND NOT EXISTS (SELECT FROM events x WHERE x.kind='transfer' AND x.idx=c.idx+1)
          AND NOT EXISTS (SELECT FROM events x WHERE x.idx>c.idx AND x.idx<t.idx
                          AND x.kind IN ('delegate','create_validator','complete_unbonding',
                                         'unbond','cancel_unbond','redelegate','complete_redelegation'))
    )
    -- Several matured entries can pay one complete_unbonding receipt.
    SELECT min(pool) AS pool FROM pairs
    HAVING count(*)=count(units) AND count(*)=count(pool) AND min(pool)=max(pool)
       AND sum(units)=g.amount_p
       AND CASE WHEN g.action='defusion_completed' THEN min(idx)=g.event_index/8-2*count(*)
                ELSE count(*)=1 END
) e
WHERE g.msg_index=-1 AND g.amount_p>0
  AND g.source_event_index%8=CASE WHEN g.action='infused' THEN 0 ELSE 2 END
  AND (e.pool='structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt'
    OR (g.action='infused' AND e.pool='structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl'));

CREATE FUNCTION sync_state.repair_staking_ledger()
RETURNS TABLE(inserted bigint,pending bigint)
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp SET structs.bulk_deferred='on' AS $$
DECLARE
    touched varchar[];
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('structs.api_work_refresh'));
    -- Correct rows are excluded before reading the archive. A different
    -- row at the same source coordinate must fail the transaction.
    WITH added AS (
        INSERT INTO structs.ledger(time,chain_id,block_height,tx_index,msg_index,event_index,
                                   address,counterparty,denom,amount_p,action,direction)
        SELECT time,chain_id,block_height,tx_index,msg_index,event_index,pool,address,denom,amount_p,action,
               CASE WHEN action='infused' THEN 'credit' ELSE 'debit' END::structs.ledger_direction
        FROM sync_state.staking_ledger_evidence
        ORDER BY time,tx_index,event_index
        RETURNING address
    )
    SELECT count(*),array_agg(DISTINCT address) INTO inserted,touched FROM added;

    IF inserted>0 THEN
        -- Read only the two module addresses. No synthetic claims, player
        -- balances, watermarks or historical notifications are changed.
        INSERT INTO structs.api_inventory AS i(owner_type,owner_id,denom,balance)
        SELECT 'address',l.address,l.denom,sum(CASE WHEN l.direction='credit' THEN l.amount_p ELSE -l.amount_p END)
        FROM structs.ledger l WHERE l.address=ANY(touched) AND l.denom='ualpha'
        GROUP BY l.address,l.denom
        ON CONFLICT (owner_type,owner_id,denom) DO UPDATE SET balance=excluded.balance
        WHERE i.balance IS DISTINCT FROM excluded.balance;
    END IF;
    SELECT count(*) INTO pending FROM sync_state.staking_ledger_gaps;
    RETURN NEXT;
END $$;
REVOKE ALL ON FUNCTION sync_state.repair_staking_ledger() FROM PUBLIC;
REVOKE ALL ON sync_state.staking_ledger_gaps,sync_state.staking_ledger_evidence FROM PUBLIC;
GRANT SELECT ON sync_state.staking_ledger_gaps,sync_state.staking_ledger_evidence TO structs_indexer;
GRANT EXECUTE ON FUNCTION sync_state.repair_staking_ledger() TO structs_indexer;

SELECT * FROM sync_state.repair_staking_ledger();
COMMIT;
