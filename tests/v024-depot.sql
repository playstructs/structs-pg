-- Transactional role and custody smoke test, safe to rerun on a fixture.
BEGIN;
SET LOCAL ROLE structs_indexer;
INSERT INTO structs.vault(owner_id,address,account_number,account_created)
VALUES ('12-990830','depot-990830',18446744073709551615,FALSE);

DO $$
BEGIN
    BEGIN
        INSERT INTO structs.vault(owner_id,address,account_number,account_created)
        VALUES ('1-990830','depot-990830',77,TRUE);
        RAISE EXCEPTION 'duplicate custody was accepted';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;
    BEGIN
        INSERT INTO structs.vault(owner_id,address,account_number,account_created)
        VALUES ('5-990830','invalid-990830',77,TRUE);
        RAISE EXCEPTION 'non-custodial owner accepted';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
END $$;

INSERT INTO structs.fleet_depot(id,guild_id,denom) VALUES ('12-990830','0-990830','uguild.0-990830');
INSERT INTO structs.fleet_depot_listing(depot_id,type_id,bid,ask,maximum,stock)
    SELECT '12-990830',i,18446744073709551615,1,0,1 FROM generate_series(2,13) i;

-- Equal-price trades may share a transaction and parties. Each shipment
-- requires its own original bank event. Ordinary depot actions have none.
INSERT INTO structs.fleet_depot_receipt
    (chain_id,block_height,phase,tx_index,msg_index,event_index,block_time,action,depot_id,detail,payment_event_index)
VALUES ('structstestnet-111',4796000,2,999,0,4,now(),'shipIn','12-990830','{}',2),
       ('structstestnet-111',4796000,2,999,1,9,now(),'shipIn','12-990830','{}',7),
       ('structstestnet-111',4796000,2,999,2,12,now(),'listing','12-990830','{}',NULL);
DO $$
BEGIN
    BEGIN
        INSERT INTO structs.fleet_depot_receipt
            (chain_id,block_height,phase,tx_index,msg_index,event_index,block_time,action,depot_id,detail,payment_event_index)
        VALUES ('structstestnet-111',4796000,2,999,3,17,now(),'import','12-990830','{}',7);
        RAISE EXCEPTION 'reused depot payment accepted';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;
    BEGIN
        INSERT INTO structs.fleet_depot_receipt
            (chain_id,block_height,phase,tx_index,msg_index,event_index,block_time,action,depot_id,detail)
        VALUES ('structstestnet-111',4796000,2,999,3,17,now(),'shipOut','12-990830','{}');
        RAISE EXCEPTION 'missing depot payment accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END $$;

INSERT INTO structs.permission(id,object_id,val) VALUES ('5-990830@1-990830','5-990830',2);
INSERT INTO structs.permission_guild_rank(object_id,guild_id,permission,rank)
VALUES ('12-990830','0-990830',16,3);
DELETE FROM structs.permission WHERE id='5-990830@1-990830';
DELETE FROM structs.permission_guild_rank WHERE object_id='12-990830';
INSERT INTO structs.struct(id,owner) VALUES ('5-990830','1-990830');
DELETE FROM structs.struct WHERE id='5-990830';

SET CONSTRAINTS ALL IMMEDIATE;
DO $$
BEGIN
    IF EXISTS(SELECT FROM structs.asset_owner WHERE address='depot-990830')
       OR (SELECT count(*) FROM structs.fleet_depot_listing WHERE depot_id='12-990830' AND stock>maximum)<>12
       OR NOT EXISTS(SELECT FROM view.fleet_depot WHERE id='12-990830' AND supply=0 AND spendable IS NULL)
       OR EXISTS(SELECT FROM structs.struct WHERE id='5-990830') THEN
        RAISE EXCEPTION 'Unexpected depot custody, inventory or retirement state';
    END IF;
END $$;
ROLLBACK;
