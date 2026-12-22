-- Run on a disposable migrated database. Includes both sides of 4,796,000.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL structs.bulk_deferred='on';
INSERT INTO sync_state.block_log(chain_id,height,block_hash,block_time,num_txs,num_events)
SELECT 'staking-fixture',h,repeat('A',64),'2026-12-28 12:00Z'::timestamptz+(h-4795999)*interval '5 seconds',2,22
FROM generate_series(4795999,4796002) AS h;
INSERT INTO sync_state.raw_blocks(chain_id,height,block_hash,block_time,num_txs)
SELECT chain_id,height,CASE WHEN height=4796001 THEN repeat('B',64) ELSE block_hash END,block_time,num_txs
FROM sync_state.block_log WHERE chain_id='staking-fixture' AND height<>4796002;
INSERT INTO sync_state.raw_tx_results(chain_id,height,tx_index,tx_hash,code,raw_json)
SELECT 'staking-fixture',h,tx,repeat('C',64),0,'{}' FROM generate_series(4795999,4796001) h,generate_series(0,1) tx;

-- One native deposit, a validator self-delegation and two consecutive
-- completions. Preserve the ordinary pool transfer and ignore reactor fuel.
INSERT INTO structs.ledger(chain_id,time,block_height,tx_index,msg_index,event_index,
                           address,counterparty,amount_p,denom,action,direction)
SELECT b.chain_id,b.block_time,b.height,t.tx,-1,t.idx,t.addr,t.cp,t.amount,'ualpha',
       t.action::structs.ledger_action,t.direction::structs.ledger_direction
FROM (VALUES
    (4795999,0,88,'owner','structsvaloper1v',18446744073709551618,'infused','debit'),
    (4795999,1,16,'self','STRUCTSVALOPER1V',37,'infused','debit'),
    (4795999,1,40,'structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl',
                  'structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt',37,'received','credit'),
    (4795999,1,41,'structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt',
                  'structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl',37,'sent','debit'),
    (4796000,-1,34,'owner','structsvaloper1v',17,'defusion_completed','credit'),
    (4796000,-1,58,'owner','structsvaloper1v',5,'defusion_completed','credit'),
    (4796000,0,64,'owner','3-1',50,'infused','debit'),
    (4796000,1,88,'owner','structsvaloper1v',18446744073709551618,'infused','debit'),
    (4796001,0,88,'owner','structsvaloper1v',18446744073709551618,'infused','debit'),
    (4796002,0,88,'owner','structsvaloper1v',18446744073709551618,'infused','debit')
) t(h,tx,idx,addr,cp,amount,action,direction)
JOIN sync_state.block_log b ON b.chain_id='staking-fixture' AND b.height=t.h;

WITH events(tx,idx,kind,attrs) AS (VALUES
    (0,0,'coin_spent','{"spender":"owner","amount":"18446744073709551618ualpha"}'::jsonb),
    (0,1,'coin_received','{"receiver":"structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt","amount":"18446744073709551618ualpha"}'),
    (0,2,'transfer','{"recipient":"structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt","amount":"18446744073709551618ualpha"}'),
    (0,4,'coin_spent','{"spender":"owner","amount":"18446744073709551618ualpha"}'),
    (0,5,'coin_received','{"receiver":"structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl","amount":"18446744073709551618ualpha"}'),
    (0,11,'delegate','{"validator":"STRUCTSVALOPER1V","delegator":"owner","amount":"18446744073709551618ualpha"}'),
    (1,0,'coin_spent','{"spender":"self","amount":"37ualpha"}'),
    (1,1,'coin_received','{"receiver":"structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt","amount":"37ualpha"}'),
    (1,2,'create_validator','{"validator":"structsvaloper1v","amount":"37ualpha"}'),
    (NULL,0,'coin_spent','{"spender":"structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt","amount":"10ualpha"}'),
    (NULL,1,'coin_received','{"receiver":"owner","amount":"10ualpha"}'),
    (NULL,2,'coin_spent','{"spender":"structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt","amount":"7ualpha"}'),
    (NULL,3,'coin_received','{"receiver":"owner","amount":"7ualpha"}'),
    (NULL,4,'complete_unbonding','{"validator":"structsvaloper1v","delegator":"owner","amount":"17ualpha"}'),
    (NULL,5,'coin_spent','{"spender":"structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt","amount":"5ualpha"}'),
    (NULL,6,'coin_received','{"receiver":"owner","amount":"5ualpha"}'),
    (NULL,7,'complete_unbonding','{"validator":"structsvaloper1v","delegator":"owner","amount":"5ualpha"}')
)
INSERT INTO sync_state.raw_attributes(chain_id,height,tx_index,event_index,key,value,composite_key)
SELECT 'staking-fixture',CASE WHEN tx IS NULL THEN 4796000 ELSE 4795999 END,tx,idx,key,value,kind||'.'||key
FROM events CROSS JOIN LATERAL jsonb_each_text(attrs||
    CASE WHEN tx IS NULL THEN '{"mode":"EndBlock"}' ELSE '{"msg_index":"0"}' END::jsonb);

-- An ambiguous deposit with two bank pairs, a stale block and an absent
-- mirror must all remain visible. Staking never falls back to amount alone.
INSERT INTO sync_state.raw_attributes(chain_id,height,tx_index,event_index,key,value,composite_key)
SELECT chain_id,h,CASE WHEN h=4796000 THEN 1 ELSE tx_index END,event_index,key,value,composite_key
FROM sync_state.raw_attributes,generate_series(4796000,4796001) h
WHERE chain_id='staking-fixture' AND height=4795999 AND tx_index=0 AND (h<>4796000 OR event_index<>2);

-- The normalized mirror retains only each event's innermost index.
-- Missing ordered evidence and a sibling call must both remain unresolved.
INSERT INTO sync_state.raw_attributes(chain_id,height,tx_index,event_index,key,value,composite_key)
SELECT chain_id,height,tx_index,event_index,'authz_msg_index','0',split_part(composite_key,'.',1)||'.authz_msg_index'
FROM sync_state.raw_attributes
WHERE chain_id='staking-fixture' AND height=4795999 AND tx_index=1 AND key='amount';

DO $$
BEGIN
    IF EXISTS (SELECT FROM sync_state.staking_ledger_evidence
               WHERE chain_id='staking-fixture' AND block_height=4795999 AND tx_index=1) THEN
        RAISE EXCEPTION 'borrowed a pair without authorization evidence';
    END IF;
    UPDATE sync_state.raw_tx_results SET raw_json='{"events":[
        {"attributes":[{"key":"authz_msg_index","value":"0"},{"key":"authz_msg_index","value":"1"}]},
        {"attributes":[{"key":"authz_msg_index","value":"0"},{"key":"authz_msg_index","value":"1"}]},
        {"attributes":[{"key":"authz_msg_index","value":"0"},{"key":"authz_msg_index","value":"2"}]}
    ]}'
    WHERE chain_id='staking-fixture' AND height=4795999 AND tx_index=1;
    IF EXISTS (SELECT FROM sync_state.staking_ledger_evidence
               WHERE chain_id='staking-fixture' AND block_height=4795999 AND tx_index=1) THEN
        RAISE EXCEPTION 'borrowed a pair from a sibling authorization';
    END IF;
    UPDATE sync_state.raw_tx_results SET raw_json=jsonb_set(raw_json,'{events,2,attributes,1,value}','"1"')
    WHERE chain_id='staking-fixture' AND height=4795999 AND tx_index=1;
END $$;

-- A conflicting ledger identity must abort the entire repair.
SAVEPOINT occupied;
INSERT INTO structs.ledger(chain_id,time,block_height,tx_index,msg_index,event_index,
                           address,counterparty,amount_p,denom,action,direction)
SELECT chain_id,block_time,height,-1,-1,59,'incorrect','owner',5,'ualpha','defusion_completed','debit'
FROM sync_state.block_log WHERE chain_id='staking-fixture' AND height=4796000;
DO $$
BEGIN
    BEGIN
        PERFORM sync_state.repair_staking_ledger();
        RAISE EXCEPTION 'conflicting identity accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    IF (SELECT count(*) FROM sync_state.staking_ledger_gaps WHERE chain_id='staking-fixture')<>7 THEN
        RAISE EXCEPTION 'partial repair escaped rollback';
    END IF;
END $$;
ROLLBACK TO occupied;
SET LOCAL structs.bulk_deferred='off';
SET LOCAL ROLE structs_indexer;
DO $$
DECLARE result record;
BEGIN
    SELECT * INTO STRICT result FROM sync_state.repair_staking_ledger();
    IF result.inserted<>4 OR result.pending<3 OR current_setting('structs.bulk_deferred')<>'off'
       OR (SELECT array_agg(block_height ORDER BY block_height) FROM sync_state.staking_ledger_gaps
           WHERE chain_id='staking-fixture') IS DISTINCT FROM ARRAY[4796000,4796001,4796002]::bigint[] THEN
        RAISE EXCEPTION 'wrong coverage or leaked notification setting %',result;
    END IF;
    IF (SELECT array_agg(event_index ORDER BY event_index) FROM structs.ledger
        WHERE chain_id='staking-fixture' AND event_index%8=3) IS DISTINCT FROM ARRAY[19,35,59,91]
       OR NOT EXISTS (SELECT FROM structs.ledger WHERE chain_id='staking-fixture' AND event_index=91
           AND address='structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl' AND amount_p=18446744073709551618
           AND counterparty='owner' AND direction='credit' AND action='infused')
       OR (SELECT count(*) FROM structs.ledger WHERE chain_id='staking-fixture')<>14 THEN
        RAISE EXCEPTION 'incorrect native staking coordinates, directions or precision';
    END IF;
    IF EXISTS (
        SELECT l.address,sum(CASE WHEN direction='credit' THEN amount_p ELSE -amount_p END)
        FROM structs.ledger l WHERE l.denom='ualpha' AND l.address IN
          ('structs1fl48vsnmsdzcv85q5d2q4z5ajdha8yu336xgfl','structs1tygms3xhhs3yv487phx3dw4a95jn7t7l966elt')
        GROUP BY l.address
        EXCEPT SELECT owner_id,balance FROM structs.api_inventory WHERE owner_type='address' AND denom='ualpha'
    ) THEN RAISE EXCEPTION 'pool balances disagree with the ledger'; END IF;
    IF (SELECT inserted FROM sync_state.repair_staking_ledger())<>0 THEN
        RAISE EXCEPTION 'second invocation changed the ledger';
    END IF;
END $$;
RESET ROLE;

-- Restoring the block alone cannot clear a failed transaction or mismatched
-- payment. A later complete archive can repair the outstanding receipt.
UPDATE sync_state.raw_blocks SET block_hash=repeat('A',64)
WHERE chain_id='staking-fixture' AND height=4796001;
UPDATE sync_state.raw_tx_results SET code=5
WHERE chain_id='staking-fixture' AND height=4796001 AND tx_index=0;
DO $$
BEGIN
    IF (SELECT inserted FROM sync_state.repair_staking_ledger())<>0 THEN
        RAISE EXCEPTION 'repaired a failed transaction';
    END IF;
    UPDATE sync_state.raw_tx_results SET code=0
    WHERE chain_id='staking-fixture' AND height=4796001 AND tx_index=0;
    UPDATE sync_state.raw_attributes SET value='18446744073709551619ualpha'
    WHERE chain_id='staking-fixture' AND height=4796001 AND tx_index=0 AND event_index=5 AND key='amount';
    IF (SELECT inserted FROM sync_state.repair_staking_ledger())<>0 THEN
        RAISE EXCEPTION 'accepted a one-unit payment mismatch';
    END IF;
    UPDATE sync_state.raw_attributes SET value='18446744073709551618ualpha'
    WHERE chain_id='staking-fixture' AND height=4796001 AND tx_index=0 AND event_index=5 AND key='amount';
    IF (SELECT inserted FROM sync_state.repair_staking_ledger())<>1 THEN
        RAISE EXCEPTION 'restored archive failed to repair the receipt';
    END IF;
END $$;
ROLLBACK;
