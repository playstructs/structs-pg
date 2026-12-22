-- The depot fixture supplies a funded player, depot, ship and reference
-- header at activation. Restore its original queue before continuing.
SAVEPOINT retirement_cases;
DELETE FROM signer.tx;
UPDATE signer.v024_retirement_cursor SET last_id=0;

CREATE FUNCTION pg_temp.retirement_height(h bigint, ts timestamptz) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    UPDATE sync_state.sync_cursor SET last_height=h,tip_height=h,last_block_time=ts;
    UPDATE sync_state.economy_contract SET last_height=h;
    UPDATE sync_state.v024_contract SET last_height=h;
    UPDATE structs.current_block SET height=h,tip_height=h;
    UPDATE structs.api_refresh_state SET source_height=h,source_time=ts;
    UPDATE structs.production_clock SET height=h,block_time=ts,submicrosecond_nanos=789;
END $$;

CREATE FUNCTION pg_temp.queue_packet(recipient text,deadline numeric) RETURNS void LANGUAGE sql AS $$
    SELECT signer.tx_vault_ibc_transfer('1-990940','1-990940','channel-1',recipient,1,'ibc/'||repeat('A',64),
        CASE WHEN deadline=0 THEN 1 ELSE 0 END,0,deadline)
$$;

DO $$
DECLARE boundary numeric:=extract(epoch FROM timestamptz '2026-10-30T01:00:00Z')*1000000000+789;
BEGIN
    -- An already claimed request belongs to the submission lifecycle.
    PERFORM pg_temp.queue_packet('claimed',boundary);
    IF signer.claim_transaction_v022() IS NULL THEN RAISE EXCEPTION 'missing packet claim'; END IF;
    -- The first 32 pending requests are healthy at the first cutoff.
    -- Counterparty height 1 must never be compared with our local tip.
    FOR i IN 1..31 LOOP
        PERFORM pg_temp.queue_packet('height-only-'||i,0);
    END LOOP;
    PERFORM pg_temp.queue_packet('future',boundary+1);
    PERFORM pg_temp.queue_packet('elapsed',boundary-1);
    PERFORM pg_temp.queue_packet('equal',boundary);

    -- The expiration pass reads the reference, independent of proof
    -- validation. Reuse a trade envelope with identical player authority
    -- to seed an unsigned sale without mining a receipt in the SQL suite.
    PERFORM signer.tx_fleet_depot_buy('1-990940','12-990940',2,'uguild.0-990940',100,'land',0);
    UPDATE signer.tx SET command='fleet-depot-sell',
        args=jsonb_build_array('12-990940','5-990941','uguild.0-990940','1','4796000',repeat('a',64),'0')
    WHERE command='fleet-depot-buy';
END $$;
CREATE TEMP TABLE original_claim AS SELECT * FROM signer.tx WHERE status='claimed';
SELECT pg_temp.retirement_height(4799599,'2026-10-30T01:00:00Z');
SET LOCAL ROLE structs_tsa;
SELECT signer.v024_retire_pending();
RESET ROLE;
DO $$
BEGIN
    IF EXISTS (SELECT FROM signer.tx t WHERE t.args->>2 IN ('equal','elapsed','future')
               AND signer.v024_depot_check(t,NULL) IS DISTINCT FROM (t.args->>2='future')) THEN
        RAISE EXCEPTION 'packet preflight lost submicrosecond precision';
    END IF;
    IF (SELECT last_id FROM signer.v024_retirement_cursor) IS DISTINCT FROM
       (SELECT id FROM signer.tx WHERE args->>2='future') OR EXISTS (SELECT FROM signer.v024_retirement) THEN
        RAISE EXCEPTION 'maintenance must advance exactly one page past healthy requests';
    END IF;
END $$;
SET LOCAL ROLE structs_tsa;
SELECT signer.v024_retire_pending();
RESET ROLE;
DO $$
BEGIN
    IF (SELECT last_id FROM signer.v024_retirement_cursor)<>0
       OR (SELECT count(*) FROM signer.v024_retirement)<>2
       OR (SELECT count(*) FROM signer.v024_retirement r JOIN signer.tx t ON t.id=r.tx_id
           WHERE t.status='error' AND t.args->>2 IN ('equal','elapsed'))<>2
       OR NOT EXISTS (SELECT FROM signer.tx WHERE status='pending' AND args->>2='future')
       OR NOT EXISTS (SELECT FROM signer.tx WHERE command='fleet-depot-sell' AND status='pending')
       OR signer.v024_sell_header('5-990941',4796000) IS NULL THEN
        RAISE EXCEPTION 'incorrect timestamp cutoff, cursor wrap or last usable sale height';
    END IF;
END $$;

SELECT pg_temp.retirement_height(4799600,'2026-10-30T01:00:01Z');
SET LOCAL ROLE structs_tsa;
SELECT signer.v024_retire_pending();
SELECT signer.v024_retire_pending();
RESET ROLE;
DO $$
BEGIN
    IF (SELECT count(*) FROM signer.v024_retirement)<>4
       OR NOT EXISTS (SELECT FROM signer.v024_retirement r JOIN signer.tx t ON t.id=r.tx_id
                      WHERE t.command='fleet-depot-sell' AND t.status='error')
       OR signer.v024_sell_header('5-990941',4796000) IS NOT NULL
       OR NOT EXISTS (SELECT FROM signer.tx WHERE status='error' AND args->>2='future')
       OR (SELECT count(*) FROM signer.tx WHERE status='pending' AND args->>2 LIKE 'height-only-%')<>31
       OR NOT EXISTS (SELECT FROM original_claim c JOIN signer.tx t ON c.id=t.id
                      WHERE to_jsonb(c)=to_jsonb(t) AND t.args->>2='claimed') THEN
        RAISE EXCEPTION 'retirement missed the expired tail or changed a claim or height-only packet';
    END IF;
END $$;
ROLLBACK TO retirement_cases;
