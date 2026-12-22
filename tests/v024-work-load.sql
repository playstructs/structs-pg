-- Disposable database only. Keep raw load fixed while production evidence changes.
\set ON_ERROR_STOP on
BEGIN;

CREATE FUNCTION pg_temp.check_load(expected numeric) RETURNS void LANGUAGE plpgsql AS $$
DECLARE effective numeric;
BEGIN
    SELECT val INTO STRICT effective FROM view.grid WHERE id='4-1-990945';
    IF effective IS DISTINCT FROM expected OR
       (SELECT val FROM structs.grid WHERE id='4-1-990945') IS DISTINCT FROM 25010 THEN
        RAISE EXCEPTION 'expected effective load %, got % or changed raw load',expected,effective;
    END IF;
END $$;

INSERT INTO structs.player(id,primary_address) VALUES ('1-990945','work-load');
INSERT INTO structs.grid(id,object_id,object_type,attribute_type,val)
VALUES ('4-1-990945','1-990945','player','structsLoad',25010);
SELECT pg_temp.check_load(25010); -- legacy
INSERT INTO structs.production_clock VALUES
    (true,'structstestnet-111',4796000,to_timestamp(1728000000),20000,1,86400,3,6,1,0);
SELECT pg_temp.check_load(25010); -- no production
INSERT INTO structs.production_slot(player_id,kind,attempt,solved_day,has_solved,progress,snapshot_load,source_height)
VALUES ('1-990945',1,0,0,false,0,25010,4796000),('1-990945',2,0,0,false,0,25010,4796000);
SELECT pg_temp.check_load(25010);

DO $$
DECLARE invalid constant numeric := 18446744073709551615;
BEGIN
    UPDATE structs.production_slot SET has_solved=true WHERE player_id='1-990945' AND kind=1;
    PERFORM pg_temp.check_load(invalid); -- no attempt
    UPDATE structs.production_slot SET attempt=1,progress=3 WHERE player_id='1-990945' AND kind=1;
    PERFORM pg_temp.check_load(invalid);
    UPDATE structs.production_slot SET progress=2,solved_day=20001 WHERE player_id='1-990945' AND kind=1;
    PERFORM pg_temp.check_load(invalid);
    UPDATE structs.production_slot SET solved_day=20000 WHERE player_id='1-990945' AND kind=1;
    PERFORM pg_temp.check_load(25010);
    UPDATE structs.production_slot SET progress=1 WHERE player_id='1-990945' AND kind=2;
    PERFORM pg_temp.check_load(invalid); -- never solved
    UPDATE structs.production_slot SET progress=0,solved_day=1 WHERE player_id='1-990945' AND kind=2;
    PERFORM pg_temp.check_load(invalid);
    UPDATE structs.production_slot SET has_solved=true,attempt=1,progress=5 WHERE player_id='1-990945' AND kind=2;
    PERFORM pg_temp.check_load(25010);
END $$;

INSERT INTO structs.struct_type(id,category,planetary_mining,passive_draw_p)
VALUES (990945,'planet','oreMiningRig',10);
INSERT INTO structs.planet(id,owner,status,map) VALUES ('2-990945','1-990945','active','{"land":["5-990945"]}');
UPDATE structs.player SET planet_id='2-990945' WHERE id='1-990945';
INSERT INTO structs.struct(id,index,type,owner,location_type,location_id,operating_ambit,slot,is_destroyed)
VALUES ('5-990945',990945,990945,'1-990945','planet','2-990945','land',0,false);
INSERT INTO structs.struct_attribute(id,object_id,object_type,attribute_type,val)
VALUES ('1-5-990945','5-990945','struct','status',7);
UPDATE structs.production_slot SET struct_id='5-990945',planet_id='2-990945',has_solved=false,progress=0,
    solved_day=0,job_day=20000,start_height=4796000,start_seconds=1728000000,start_nanos=0,draw=10,
    step=1,work=1,header=decode(repeat('aa',32),'hex'),challenge=decode(repeat('bb',32),'hex'),version=1
WHERE player_id='1-990945' AND kind=1;
-- An invalid challenge and missing planet attributes leave no evidence
-- for either a current or an expired booking.
SELECT pg_temp.check_load(18446744073709551615);
UPDATE structs.production_clock SET day=20001,height=4796001,block_time=to_timestamp(1728086400);
SELECT pg_temp.check_load(18446744073709551615);
-- The keeper can cancel a corrupt job when both raw mirrors and the
-- current home slot corroborate its draw.
INSERT INTO structs.planet_attribute(id,object_id,object_type,attribute_type,val)
VALUES ('12-2-990945','2-990945','planet','blockStartOreMine',4796000),
       ('14-2-990945','2-990945','planet','oreMiningActiveQuantity',1);
SELECT pg_temp.check_load(25000);
UPDATE structs.planet SET map='{}' WHERE id='2-990945';
SELECT pg_temp.check_load(18446744073709551615);
UPDATE structs.planet SET map='{"land":["5-990945"]}' WHERE id='2-990945';
UPDATE structs.planet_attribute SET val=2 WHERE id='14-2-990945';
SELECT pg_temp.check_load(18446744073709551615);
-- A correct v1 job can instead corroborate stale mirrors. The start
-- time is checked against the original job day, even after rollover.
UPDATE structs.production_slot
SET challenge=decode('b210c6a3ee64da84d406fb781166165e45d37ab70394300692521f8e94936086','hex')
WHERE player_id='1-990945' AND kind=1;
SELECT pg_temp.check_load(25000);
UPDATE structs.production_slot SET start_seconds=1728086400 WHERE player_id='1-990945' AND kind=1;
SELECT pg_temp.check_load(18446744073709551615);
UPDATE structs.production_slot SET start_seconds=1728000000 WHERE player_id='1-990945' AND kind=1;
UPDATE structs.player SET planet_id=NULL WHERE id='1-990945';
SELECT pg_temp.check_load(18446744073709551615);
UPDATE structs.player SET planet_id='2-990945' WHERE id='1-990945';
UPDATE structs.production_clock SET day=20000,height=4796000,block_time=to_timestamp(1728000000);
SELECT pg_temp.check_load(25010);
UPDATE structs.production_clock SET work=2;
SELECT pg_temp.check_load(18446744073709551615);
UPDATE structs.production_clock SET day=20001,height=4796001,block_time=to_timestamp(1728086400);
SELECT pg_temp.check_load(25000);
UPDATE structs.struct_type SET movable=true WHERE id=990945;
SELECT pg_temp.check_load(18446744073709551615);
UPDATE structs.struct_type SET movable=false WHERE id=990945;
-- A corrupt idle refinery also blocks the expired mine's discount.
UPDATE structs.production_slot SET progress=6 WHERE player_id='1-990945' AND kind=2;
SELECT pg_temp.check_load(18446744073709551615);
UPDATE structs.production_slot SET progress=5 WHERE player_id='1-990945' AND kind=2;
SELECT pg_temp.check_load(25000);
-- A valid mine mirror cannot rescue a refinery with a corrupt challenge.
UPDATE structs.planet_attribute SET val=1 WHERE id='14-2-990945';
DELETE FROM structs.production_slot WHERE player_id='1-990945' AND kind=2;
UPDATE structs.production_slot SET kind=2 WHERE player_id='1-990945';
UPDATE structs.struct_type SET planetary_mining='noPlanetaryMining',planetary_refinery='oreRefinery' WHERE id=990945;
SELECT pg_temp.check_load(18446744073709551615);
INSERT INTO structs.planet_attribute(id,object_id,object_type,attribute_type,val)
VALUES ('13-2-990945','2-990945','planet','blockStartOreRefine',4796000),
       ('15-2-990945','2-990945','planet','oreRefiningActiveQuantity',1);
SELECT pg_temp.check_load(25000);
ROLLBACK;
