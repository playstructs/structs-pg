-- Disposable fixture. Roll back all test rows and role changes.
\set ON_ERROR_STOP on
BEGIN;
\ir fixtures/v022-signer.sql
UPDATE sync_state.sync_cursor SET last_height=4795999,tip_height=4795999;
UPDATE structs.current_block SET height=4795999,tip_height=4795999;
UPDATE sync_state.economy_contract SET last_height=4795999;
UPDATE structs.api_refresh_state SET source_height=4795999;
INSERT INTO structs.struct(id,index,type,owner,location_type,location_id,operating_ambit,slot)
VALUES ('5-990940',990940,1,'1-990940','fleet','9-990940','space',0),
       ('5-990941',990941,2,'1-990940','fleet','9-990940','land',1);
DO $$
BEGIN
    IF signer.v024_active() OR NOT signer.permission_check('queuekeya','5-990940',16)
        THEN RAISE EXCEPTION 'pre-activation authority changed'; END IF;
    PERFORM signer.tx_permission_grant_on_object('1-990940','5-990940','1-990941',16);
    BEGIN
        PERFORM signer.tx_permission_guild_rank_set('1-990940','12-990940','0-990940',16,10);
        RAISE EXCEPTION 'queued grant on a reserved prefix';
    EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
    END;
    BEGIN
        PERFORM signer.tx_fleet_depot_sabotage('1-990940','12-990940',2);
        RAISE EXCEPTION 'pre-activation command accepted';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END $$;

UPDATE sync_state.sync_cursor SET last_height=4796000,tip_height=4796000;
UPDATE structs.current_block SET height=4796000,tip_height=4796000;
UPDATE sync_state.economy_contract SET last_height=4796000;
UPDATE structs.api_refresh_state SET source_height=4796000;
INSERT INTO structs.api_refresh_state(model,source_height,source_time,inventory_authority)
SELECT m,4796000,'2026-10-30T00:00:00Z','ledger'
FROM unnest(ARRAY['guild_bank','leaderboard_player','leaderboard_guild','leaderboard_reactor',
                  'leaderboard_provider','leaderboard_substation','work']) m;
INSERT INTO sync_state.v024_contract VALUES('structstestnet-111',4796000,repeat('A',64),4796000,repeat('A',64));
\ir fixtures/v024-activation.sql
INSERT INTO structs.production_clock VALUES(true,'structstestnet-111',4796000,'2026-10-30T00:00:00Z',
    20756,1,86400,3,6,1,0);
INSERT INTO sync_state.block_log(chain_id,height,block_hash,block_time,num_txs,num_events)
VALUES ('structstestnet-111',4796000,repeat('A',64),'2026-10-30T00:00:00Z',0,0);

INSERT INTO structs.guild(id,owner) VALUES ('0-990941','1-990940');
INSERT INTO structs.vault(owner_id,address,account_number,account_created) VALUES
    ('12-990940','test-seller',990940,true),('12-990941','test-buyer',990941,true),
    ('0-990941','test-bank',990942,true),('1-990940','test-player',990943,true);
INSERT INTO structs.api_inventory(owner_type,owner_id,denom,balance) VALUES
    ('address','test-seller','uguild.0-990940',300),('address','test-buyer','uguild.0-990940',300),
    ('address','test-player','uguild.0-990940',300),('address','test-bank','uguild.0-990940',300),
    ('address','test-bank','ualpha',300),('address','test-buyer','ualpha',300),
    ('address','test-player','ibc/'||repeat('A',64),300);
INSERT INTO structs.substation(id,owner,deletion_pending)
VALUES ('4-990940','1-990940',false),('4-990941','1-990941',false);
INSERT INTO structs.fleet_depot(id,guild_id,denom,substation_id)
VALUES ('12-990940','0-990940','uguild.0-990940','4-990940'),
       ('12-990941','0-990941','uguild.0-990941','4-990941');
INSERT INTO structs.fleet_depot_listing(depot_id,type_id,bid,ask,maximum,stock)
    SELECT d,i,50,100,10,CASE WHEN i=2 AND d='12-990940' THEN 2 ELSE 0 END
    FROM unnest(ARRAY['12-990940','12-990941']) d CROSS JOIN generate_series(2,13) i;
INSERT INTO structs.grid(id,object_id,attribute_type,val) VALUES
    ('6-4-990940','4-990940','connectionCapacity',1000),
    ('6-4-990941','4-990941','connectionCapacity',1000),
    ('2-1-990940','1-990940','capacity',50000),
    ('4-1-990940','1-990940','structsLoad',25010);
INSERT INTO structs.struct_type(id,category,build_limit,passive_draw_p,max_health,possible_ambit)
    SELECT i,'fleet',4,10,20,4 FROM generate_series(2,13) i;
INSERT INTO structs.planet(id,owner,status,location_list_count)
VALUES ('2-990940','1-990940','active',0);
INSERT INTO structs.fleet(id,owner,location_type,location_id,status,command_struct,land_slots,map)
VALUES ('9-990940','1-990940','planet','2-990940','onStation','5-990940',2,'{"land":["","5-990941"]}');
UPDATE structs.player SET planet_id='2-990940',fleet_id='9-990940' WHERE id='1-990940';
INSERT INTO structs.struct_attribute(id,object_id,attribute_type,val)
VALUES ('1-5-990940','5-990940','status',7),('1-5-990941','5-990941','status',135),
    ('0-5-990941','5-990941','health',20),('6-1-990940-2','1-990940','typeCount',1);

-- Stored primary power may still include a slashed or unavailable source.
-- The signer may simulate a candidate, but the read model must not claim
-- confirmed readiness until the connection alone covers effective load.
SAVEPOINT power_cases;
UPDATE structs.struct_type SET can_defend=true WHERE id=2;
UPDATE structs.struct SET is_destroyed=false WHERE id IN ('5-990940','5-990941');
INSERT INTO structs.struct_defender(defending_struct_id,protected_struct_id)
VALUES ('5-990941','5-990940');
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM view.struct_defender_v024 WHERE defending_struct_id='5-990941'
                   AND estimated_ready AND ready IS NULL AND NOT power_checked)
       OR NOT signer.v024_ship_check('1-990940',2,'land',0,NULL) THEN
        RAISE EXCEPTION 'primary-dependent candidate requires simulation';
    END IF;
    UPDATE structs.player SET substation_id='4-990940' WHERE id='1-990940';
    UPDATE structs.grid SET val=0 WHERE id='2-1-990940';
    UPDATE structs.grid SET val=25010 WHERE id='6-4-990940';
    IF NOT EXISTS (SELECT FROM view.struct_defender_v024 WHERE defending_struct_id='5-990941'
                   AND ready AND power_checked)
       OR signer.v024_ship_check('1-990940',2,'land',0,NULL) THEN
        RAISE EXCEPTION 'power covers the defender but excludes a new hull';
    END IF;
    UPDATE structs.grid SET val=25020 WHERE id='6-4-990940';
    IF NOT signer.v024_ship_check('1-990940',2,'land',0,NULL) THEN
        RAISE EXCEPTION 'valid headroom at exact capacity';
    END IF;
    DELETE FROM structs.substation WHERE id='4-990940';
    IF NOT EXISTS (SELECT FROM view.struct_defender_v024 WHERE defending_struct_id='5-990941'
                   AND NOT ready AND power_checked AND NOT estimated_ready)
       OR signer.v024_ship_check('1-990940',2,'land',0,NULL) THEN
        RAISE EXCEPTION 'orphan connection cannot supply a defender or a trade';
    END IF;
END $$;
ROLLBACK TO power_cases;

CREATE FUNCTION pg_temp.depot_allowed(expected boolean, msg text, key varchar DEFAULT 'queuekeya') RETURNS void
LANGUAGE plpgsql AS $$
DECLARE t signer.tx%ROWTYPE;
BEGIN
    SELECT * INTO STRICT t FROM signer.tx ORDER BY id DESC LIMIT 1;
    IF signer.v024_depot_command(t.command::text) AND coalesce(signer.v024_depot_check(t,key),false)<>expected THEN
        RAISE EXCEPTION 'depot check failed for %: % %',msg,t.command,t.args;
    END IF;
    IF EXISTS (SELECT FROM signer.authorized_accounts_v022(t.id) a WHERE a.address=key)<>expected THEN
        RAISE EXCEPTION 'account selection failed for %: % %',msg,t.command,t.args;
    END IF;
END $$;

CREATE FUNCTION pg_temp.depot_refuses(request text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE 'SELECT '||request;
    RAISE EXCEPTION 'unexpectedly queued %',request;
EXCEPTION WHEN SQLSTATE '22023' THEN NULL;
END $$;

SELECT pg_temp.depot_refuses($q$signer.tx_permission_set_on_object('1-990940','5-990940','1-990941',16)$q$);
SELECT pg_temp.depot_refuses($q$signer.tx_permission_grant_on_object('1-990940','12-990941','1-990941',1)$q$);
SELECT pg_temp.depot_refuses($q$signer.tx_permission_guild_rank_set('1-990940','12-990941','0-990940',16,10)$q$);
SELECT pg_temp.depot_refuses($q$signer.tx_vault_send('1-990940','0-990941','12-990941',1,'ualpha')$q$);
SELECT pg_temp.depot_refuses($q$signer.tx_vault_ibc_transfer('1-990940','0-990941','channel-1','remote',1,'ualpha',100)$q$);
SELECT pg_temp.depot_refuses($q$signer.tx_fleet_depot_buy('1-990940','12-990940',2,'uguild.0-990940',99,'land',0)$q$);
SELECT pg_temp.depot_refuses($q$signer.tx_fleet_depot_sell('1-990940','12-990940','5-990941','uguild.0-990940',1,4796000,repeat('a',64),'0')$q$);

\ir fixtures/v024-signer-retry.sql
\ir fixtures/v024-signer-retirement.sql

DO $$
DECLARE probe signer.tx%ROWTYPE;
BEGIN
    IF NOT signer.v024_active() OR signer.permission_check('queuekeya','5-990940',16)
       OR signer.permission_object_owner('5-990940') IS DISTINCT FROM '1-990940'
       OR signer.permission_object_owner('12-990999') IS NOT NULL
       OR signer.permission_check('queuekeya','12-990940',16) THEN
        RAISE EXCEPTION 'new hull or depot authority failed';
    END IF;
    PERFORM pg_temp.depot_allowed(false,'pre-H hull grant retired');
    SELECT * INTO STRICT probe FROM signer.tx ORDER BY id DESC LIMIT 1;
    probe.object_id:='12-990941';
    probe.args:='["12-990941","1-990941","1042"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'pre-H depot grant reused'; END IF;
    probe.prepared_height:=4796000;
    IF signer.v024_depot_check(probe,NULL) IS NOT TRUE THEN RAISE EXCEPTION 'valid depot mask'; END IF;
    probe.args:='["12-990941","1-990941","1"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'invalid depot mask'; END IF;
    probe.command:='permission-guild-rank-set';
    probe.args:='["12-990941","0-990940","16","1"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'foreign rank'; END IF;
    probe.args:='["12-990941","0-990941","2","1"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'administrative rank'; END IF;
    probe.args:='["12-990941","0-990941","16","1"]';
    IF signer.v024_depot_check(probe,NULL) IS NOT TRUE THEN RAISE EXCEPTION 'valid rank'; END IF;
    PERFORM signer.tx_permission_guild_rank_set('1-990940','12-990941','0-990941',16,10);
    PERFORM pg_temp.depot_allowed(true,'owner grants parent rank');
    PERFORM signer.tx_permission_grant_on_object('1-990940','12-990941','1-990941',16);
    PERFORM pg_temp.depot_allowed(true,'owner delegates transfer');
    PERFORM pg_temp.depot_allowed(false,'transfer key lacks admin','queuerestricted');
    INSERT INTO structs.permission_guild_rank(object_id,guild_id,permission,rank)
    VALUES ('12-990940','0-990940',16,10),('12-990940','0-990940',2,10);
    IF NOT signer.permission_check('queuekeya','12-990940',16)
       OR signer.permission_check('queuekeya','12-990940',2) THEN RAISE EXCEPTION 'rank mask mismatch'; END IF;
    UPDATE structs.player SET guild_rank=0 WHERE id='1-990940';
    IF signer.permission_check('queuekeya','12-990940',16) THEN RAISE EXCEPTION 'zero rank'; END IF;
    UPDATE structs.player SET guild_rank=10 WHERE id='1-990940';
    PERFORM signer.tx_fleet_depot_update_listing('1-990940','12-990940',2,0,100,0);
    PERFORM pg_temp.depot_allowed(true,'lower maximum below stock');
    DELETE FROM structs.permission_guild_rank WHERE object_id='12-990940';
    PERFORM pg_temp.depot_allowed(false,'changed rank');
    PERFORM signer.tx_substation_fleet_depot_disconnect('1-990940','12-990940','4-990940');
    PERFORM pg_temp.depot_allowed(true,'station owner ejects');
    PERFORM pg_temp.depot_allowed(false,'non-admin key cannot eject','queuerestricted');
    PERFORM signer.tx_substation_fleet_depot_connect('1-990940','12-990941','4-990940');
    PERFORM pg_temp.depot_allowed(true,'station move');
    INSERT INTO structs.grid(id,object_id,attribute_type,val) VALUES
        ('5-4-990940','4-990940','power',18446744073709551615),
        ('7-4-990940','4-990940','connectionCount',18446744073709551614);
    PERFORM pg_temp.depot_allowed(true,'last available connection at maximum power');
    UPDATE structs.grid SET val=18446744073709551615 WHERE id='7-4-990940';
    PERFORM pg_temp.depot_allowed(false,'connection count overflow');
    DELETE FROM structs.grid WHERE id IN ('5-4-990940','7-4-990940');
    UPDATE structs.substation SET deletion_pending=true WHERE id='4-990940';
    PERFORM pg_temp.depot_allowed(false,'closing destination');
    UPDATE structs.substation SET deletion_pending=false WHERE id='4-990940';
    PERFORM signer.tx_fleet_depot_import('1-990940','12-990940',2,'uguild.0-990940',200,'12-990941',2);
    PERFORM pg_temp.depot_allowed(true,'import in seller currency');
    UPDATE structs.fleet_depot_listing SET maximum=1 WHERE depot_id='12-990941' AND type_id=2;
    PERFORM pg_temp.depot_allowed(false,'import intake changed');
    PERFORM signer.tx_fleet_depot_buy('1-990940','12-990940',2,'uguild.0-990940',100,'land',0);
    PERFORM pg_temp.depot_allowed(true,'retail');
    PERFORM pg_temp.depot_allowed(false,'transfer alone cannot buy','queuerestricted');
    -- A direct transfer can fund a deterministic ordinary vault before its
    -- first use creates a reverse mapping. Custody collisions still fail.
    DELETE FROM structs.vault WHERE owner_id='1-990940';
    INSERT INTO structs.api_inventory(owner_type,owner_id,denom,balance) VALUES
        ('address',signer.v024_vault_source('1-990940'),'uguild.0-990940',100),
        ('address',signer.v024_vault_source('0-990940'),'uguild.0-990940',100);
    PERFORM pg_temp.depot_allowed(true,'first retail purchase');
    IF NOT signer.v024_vault_funded('0-990940','uguild.0-990940',100)
       OR signer.v024_vault_funded('0-990940','uguild.0-990940',101)
       OR signer.v024_vault_funded('12-990999','uguild.0-990940',1)
       THEN RAISE EXCEPTION 'first-use funding'; END IF;
    INSERT INTO structs.vault(owner_id,address,account_number,account_created)
    VALUES ('1-990941',signer.v024_vault_source('1-990940'),990944,true);
    PERFORM pg_temp.depot_allowed(false,'reverse mapping conflict');
    DELETE FROM structs.vault WHERE owner_id='1-990941';
    INSERT INTO structs.player_address(address,player_id,guild_id,status)
    VALUES(signer.v024_vault_source('1-990940'),'1-990941','0-990940','approved');
    PERFORM pg_temp.depot_allowed(false,'approved key conflict');
    DELETE FROM structs.player_address WHERE address=signer.v024_vault_source('1-990940');
    UPDATE structs.api_inventory SET balance=99 WHERE owner_id=signer.v024_vault_source('1-990940');
    PERFORM pg_temp.depot_allowed(false,'first purchase underfunded');
    INSERT INTO structs.vault(owner_id,address,account_number,account_created)
    VALUES ('1-990940','test-player',990943,true);
    UPDATE structs.planet SET location_list_count=1 WHERE id='2-990940';
    PERFORM pg_temp.depot_allowed(false,'visitor');
    UPDATE structs.planet SET location_list_count=0 WHERE id='2-990940';
    IF NOT signer.v024_ship_check('1-990940',2,'land',1,'5-990941') THEN RAISE EXCEPTION 'sale hull'; END IF;
    IF signer.v024_sell_receipt('1-990940','5-990941',2,'4796000',repeat('a',64),'0')
       OR signer.v024_sell_receipt('1-990940','5-990941',2,'4795999',repeat('a',64),'01') THEN
       RAISE EXCEPTION 'incorrect sale receipt accepted';
    END IF;
    UPDATE structs.struct_attribute SET val=19 WHERE id='0-5-990941';
    IF signer.v024_ship_check('1-990940',2,'land',1,'5-990941') THEN RAISE EXCEPTION 'damaged hull'; END IF;
    UPDATE structs.grid SET val=10 WHERE id='6-4-990940';
    PERFORM signer.tx_fleet_depot_sabotage('1-990940','12-990940',2);
    PERFORM pg_temp.depot_allowed(true,'shortage');
    UPDATE structs.grid SET val=1000 WHERE id='6-4-990940';
    PERFORM pg_temp.depot_allowed(false,'power recovered');
    PERFORM signer.tx_vault_send('1-990940','0-990941','12-990941',100,'uguild.0-990940');
    PERFORM pg_temp.depot_allowed(true,'fund');
    SELECT * INTO STRICT probe FROM signer.tx ORDER BY id DESC LIMIT 1;
    probe.args:='["0-990941","12-990941","100ualpha"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'native depot funding'; END IF;
    probe.args:='["0-990941","12-990940","100uguild.0-990940"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'foreign guild funding'; END IF;
    PERFORM signer.tx_vault_send('1-990940','12-990941','0-990941',100,'ualpha');
    PERFORM pg_temp.depot_allowed(true,'withdraw');
    PERFORM signer.tx_vault_ibc_transfer('1-990940','1-990940','channel-1','remote',100,'ibc/'||repeat('A',64),10,1,0,'memo');
    PERFORM pg_temp.depot_allowed(true,'outbound voucher');
    SELECT * INTO STRICT probe FROM signer.tx ORDER BY id DESC LIMIT 1;
    IF probe.flags<>'{"packet-timeout-height":"10","packet-timeout-revision":"1","packet-memo":"memo"}'
      THEN RAISE EXCEPTION 'unexpected flags: %',probe.flags; END IF;
    probe.flags:='{"packet-timeout-revision":"1"}';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'revision without timeout height'; END IF;
    probe.flags:='{"packet-timeout-timestamp":"1"}';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'expired packet'; END IF;
    probe.flags:='{"packet-timeout-timestamp":"18446744073709551615"}';
    IF signer.v024_depot_check(probe,NULL) IS NOT TRUE THEN RAISE EXCEPTION 'valid packet timestamp'; END IF;
    probe.object_id:='0-990941';
    probe.args:='["0-990941","channel-0","remote","1ualpha"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'closed native export'; END IF;
    probe.object_id:='12-990941';
    probe.args:='["12-990941","channel-0","remote","1ualpha"]';
    IF signer.v024_depot_check(probe,NULL) THEN RAISE EXCEPTION 'restricted depot export'; END IF;
    UPDATE structs.api_inventory SET balance=99 WHERE owner_id='test-player' AND denom LIKE 'ibc/%';
    PERFORM pg_temp.depot_allowed(false,'voucher balance changed');
END $$;

DO $$
DECLARE d view.fleet_depot%ROWTYPE; l view.fleet_depot_listing%ROWTYPE;
BEGIN
    UPDATE structs.vault SET account_created=false WHERE owner_id='12-990940';
    SELECT * INTO STRICT d FROM view.fleet_depot WHERE id='12-990940';
    SELECT * INTO STRICT l FROM view.fleet_depot_listing WHERE depot_id=d.id AND type_id=2;
    IF d.spendable IS NOT NULL OR l.bid_quantity IS NOT NULL
       OR NOT signer.v024_sale_available(d,l,50) OR signer.v024_sale_available(d,l,51)
       THEN RAISE EXCEPTION 'adopted account should require live simulation'; END IF;
    d.balance:=49;
    IF signer.v024_sale_available(d,l,1) THEN RAISE EXCEPTION 'cannot cover bid'; END IF;
    d.balance:=300; d.spendable:=49;
    IF signer.v024_sale_available(d,l,1) THEN RAISE EXCEPTION 'known insufficient spendable'; END IF;
    d.spendable:=NULL; d.supply:=d.draw+l.unit_draw-1;
    IF signer.v024_sale_available(d,l,1) THEN RAISE EXCEPTION 'insufficient power'; END IF;
    d.supply:=1000; l.maximum:=l.stock;
    IF signer.v024_sale_available(d,l,1) THEN RAISE EXCEPTION 'full listing'; END IF;
END $$;

DO $$
BEGIN
    INSERT INTO sync_state.block_log(chain_id,height,block_hash,block_time,num_txs,num_events)
    VALUES ('structstestnet-111',4796001,repeat('B',64),now(),1,2);
    UPDATE structs.production_clock SET height=4796001;
    INSERT INTO sync_state.v024_event(chain_id,block_height,block_hash,block_time,phase,tx_index,
        msg_index,event_index,event_type,payload)
    VALUES ('structstestnet-111',4796001,repeat('B',64),now(),2,1,0,1,'structs.structs.EventWork',
        '{"action":"opened","job":{"objectId":"5-990941","category":"build"}}');
    INSERT INTO structs.struct_lifecycle(chain_id,block_height,phase,tx_index,msg_index,event_index,
        block_time,struct_id,action,status,detail)
    VALUES ('structstestnet-111',4796001,2,1,0,2,now(),'5-990942','shipIn',135,'{}');
    IF signer.v024_sell_header('5-990941',4796000) IS NOT NULL
       OR signer.v024_sell_header('5-990942',4796000) IS NOT NULL
       OR signer.v024_sell_header('5-990941',4796001) IS NULL
       OR signer.v024_sell_header('5-990942',4796001) IS NULL
       OR signer.v024_sell_header('5-990940',4796000) IS NULL
       THEN RAISE EXCEPTION 'hull creation height'; END IF;
    UPDATE structs.production_clock SET height=4799600;
    IF signer.v024_sell_header('5-990941',4796001) IS NULL
       OR signer.v024_sell_header('5-990940',4796000) IS NOT NULL
       THEN RAISE EXCEPTION 'sale reference window'; END IF;
END $$;
ROLLBACK;
