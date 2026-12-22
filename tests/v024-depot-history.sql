-- Disposable database only. Roll back all ledger and projection changes.
\set ON_ERROR_STOP on
BEGIN;
DELETE FROM sync_state.sync_cursor;
DELETE FROM structs.current_block;
DELETE FROM structs.api_refresh_state WHERE model='inventory';
INSERT INTO sync_state.sync_cursor(chain_id,last_height,last_block_time)
VALUES ('structstestnet-111',4796000,'2026-10-30T00:00:00Z');
INSERT INTO structs.current_block(chain,height) VALUES ('structstestnet-111',4796000);
INSERT INTO structs.api_refresh_state(model,source_height,source_time,inventory_authority)
VALUES ('inventory',4796000,'2026-10-30T00:00:00Z','current-claims-v1');
INSERT INTO structs.player(id,primary_address) VALUES ('1-990970','depot-history');

SET LOCAL ROLE structs_indexer;
INSERT INTO structs.ledger(address,block_height,denom,amount_p,direction,action) VALUES
    ('depot-history',4796000,'struct-2',1,'credit','purchase'),
    ('depot-history',4796000,'struct-13',3,'debit','sale'),
    ('depot-history',4796000,'uguild.0-990970',10000000,'credit','received'),
    ('depot-history',4796000,'uguild.0-990970',1500000,'debit','purchase'),
    ('depot-history',4796000,'ualpha',2500000,'credit','sale'),
    ('depot-history',4796000,'struct-2',6,'credit','received'),
    ('depot-history',4796000,'struct-2',1,'debit',NULL),
    ('depot-history',4796000,'struct-14',2,'credit','sale'),
    ('depot-history',4796000,'ualpha.infused',99,'credit','infused');

DO $$
DECLARE a varchar[]:=ARRAY['depot-history'];
BEGIN
    IF EXISTS (SELECT FROM generate_series(1,14) i
               WHERE structs.is_depot_struct('struct-'||i,'sale') IS DISTINCT FROM (i BETWEEN 2 AND 13))
       OR structs.is_depot_struct('struct-02','purchase') IS NOT FALSE
       OR structs.is_depot_struct('struct-2.infused','purchase') IS NOT FALSE
       OR structs.is_depot_struct(NULL,NULL) IS NOT FALSE THEN
        RAISE EXCEPTION 'incorrect depot type or null handling';
    END IF;
    IF (SELECT count(*) FROM structs.ledger WHERE address=a[1] AND structs.is_depot_struct(denom,action)
          AND amount=amount_p AND amount IN (1,3))<>2
       OR structs.unit_legacy_format(18446744073709551615,'struct-13') IS DISTINCT FROM 18446744073709551615
       OR structs.unit_display_format(18446744073709551615,'struct-13') IS DISTINCT FROM '18446744073709551615 struct-13'
       OR structs.unit_display_format(2.00,'struct-2') IS DISTINCT FROM '2 struct-2'
       OR structs.unit_legacy_format(1500000,'uguild.0-990970') IS DISTINCT FROM 1
       OR structs.unit_legacy_format(2500000,'ualpha') IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION 'history lost whole hull counts or bank unit formatting changed';
    END IF;
    IF (SELECT jsonb_object_agg(denom,balance) FROM structs.api_inventory_address_expected(a,false))
        IS DISTINCT FROM '{"uguild.0-990970":8500000,"ualpha":2500000,"struct-2":5,"struct-14":2,"ualpha.infused":99}'::jsonb
       OR (SELECT jsonb_object_agg(denom,balance) FROM structs.api_inventory_address_expected(a))
        IS DISTINCT FROM '{"uguild.0-990970":8500000,"ualpha":2500000,"struct-2":5,"struct-14":2,"ualpha.infused":null,"ualpha.defusing":null}'::jsonb THEN
        RAISE EXCEPTION 'address repair confused hull history, bank assets or current staking claims';
    END IF;

    INSERT INTO structs.api_inventory(owner_type,owner_id,denom,balance)
        SELECT * FROM structs.api_inventory_expected(true) WHERE owner_id IN (a[1],'1-990970');
    IF (SELECT count(*) FROM structs.api_inventory WHERE owner_id IN (a[1],'1-990970') AND denom='struct-2' AND balance=5)<>2
       OR EXISTS (SELECT FROM structs.api_inventory WHERE owner_id IN (a[1],'1-990970') AND denom='struct-13')
       OR EXISTS (SELECT FROM structs.api_inventory_reconcile(false) WHERE owner_id IN (a[1],'1-990970')) THEN
        RAISE EXCEPTION 'full inventory rebuild and reconciliation disagree';
    END IF;
    INSERT INTO structs.api_inventory(owner_type,owner_id,denom,balance) VALUES ('address',a[1],'struct-13',-3);
    IF NOT EXISTS (SELECT FROM structs.api_inventory_reconcile(false) WHERE owner_id=a[1]
                   AND denom='struct-13' AND api_balance=-3 AND ledger_balance IS NULL) THEN
        RAISE EXCEPTION 'reconciliation failed to identify stray hull balance';
    END IF;
END $$;
ROLLBACK;
