-- Run on a disposable migrated database.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL structs.bulk_deferred='on';
INSERT INTO structs.reactor(id,validator)
VALUES ('3-998731','reactor-fractional'),('3-998732','reactor-empty');

INSERT INTO structs.ledger(time,chain_id,block_height,tx_index,msg_index,event_index,
                           address,counterparty,amount_p,denom,action,direction)
SELECT now(),'balance-fixture',4795999,0,-1,n,'reactor-fractional','test-owner',
       units,denomination,'infused',movement::structs.ledger_direction
FROM (VALUES (1,600000,'ualpha.infused','credit'),
             (9,500000,'ualpha.infused','credit'),
             (17,100000,'ualpha.infused','debit'),
             (25,1800000,'ualpha.defusing','credit'),
             (33,900000,'ualpha.defusing','debit'),
             (41,11,'ore','credit')) AS f(n,units,denomination,movement);

DO $$
BEGIN
    IF (SELECT jsonb_object_agg(denom,balance) FROM view.reactor_inventory WHERE id='3-998731')
        IS DISTINCT FROM '{"alpha.infused":1,"alpha.defusing":0,"ore":11}'::jsonb
       OR NOT EXISTS (SELECT FROM view.reactor_inventory WHERE id='3-998732'
                       AND denom IS NULL AND balance IS NULL) THEN
        RAISE EXCEPTION 'reactor inventory lost precision or changed display units';
    END IF;
END $$;
ROLLBACK;
