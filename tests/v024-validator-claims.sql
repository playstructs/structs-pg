-- Disposable database. The same ledger must serve both authorities.
\set ON_ERROR_STOP on
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('structs.api_work_refresh'));
SET LOCAL structs.bulk_deferred='on';

INSERT INTO structs.ledger(address,amount_p,block_height,time,action,direction,denom)
VALUES ('structsvaloper1'||repeat('p',38),9000000,1,now(),'infused','credit','ualpha.infused'),
       ('structsvaloper1'||repeat('p',38),7,1,now(),'received','credit','ualpha'),
       ('STRUCTSVALOPER1'||repeat('Q',38),500000,1,now(),'defusion_started','credit','ualpha.defusing'),
       ('structs1'||repeat('p',38),9000000,1,now(),'infused','credit','ualpha.infused');

DO $$
DECLARE
    operator_id varchar:='structsvaloper1'||repeat('p',38);
    upper_id varchar:='STRUCTSVALOPER1'||repeat('Q',38);
    wallet varchar:='structs1'||repeat('p',38);
    ids varchar[]:=ARRAY[operator_id,upper_id,wallet];
BEGIN
    IF (SELECT count(*) FROM structs.api_inventory_address_expected(ids,FALSE)
        WHERE (address=operator_id AND denom='ualpha.infused' AND balance=9000000)
           OR (address=upper_id AND denom='ualpha.defusing' AND balance=500000))<>2 THEN
        RAISE EXCEPTION 'lost the validator side of staking history';
    END IF;
    IF EXISTS (SELECT FROM structs.api_inventory_address_expected(ids,TRUE)
               WHERE address IN (operator_id,upper_id) AND denom IN ('ualpha.infused','ualpha.defusing'))
       OR NOT EXISTS (SELECT FROM structs.api_inventory_address_expected(ids,TRUE)
                      WHERE address=operator_id AND denom='ualpha' AND balance=7)
       OR (SELECT count(*) FROM structs.api_inventory_address_expected(ids,TRUE)
           WHERE address=wallet AND denom IN ('ualpha.infused','ualpha.defusing') AND balance IS NULL)<>2 THEN
        RAISE EXCEPTION 'operator history, bank balance or missing account evidence misclassified';
    END IF;
END $$;
ROLLBACK;
