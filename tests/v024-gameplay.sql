-- Disposable migrated clone only. Roll back activity, work and cache writes.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL client_min_messages='warning';
SET LOCAL structs.bulk_deferred='on';

-- A pre-upgrade defense pair. Both players are known before the hull is sold.
INSERT INTO structs.player_object(object_id,player_id)
VALUES ('5-99082480','1-99082480'),('5-99082481','1-99082481');
SET LOCAL ROLE structs_indexer;
INSERT INTO structs.planet_activity(time,seq,planet_id,block_height,category,detail)
VALUES (now(),1,'2-99082480',4795999,'struct_defense_add',
    '{"defender_struct_id":"5-99082480","protected_struct_id":"5-99082481"}');
DO $$
BEGIN
    IF (SELECT count(*) FROM structs.planet_activity_player
        WHERE time=now() AND planet_id='2-99082480' AND seq=1)<>2 THEN
        RAISE EXCEPTION 'missing legacy attribution';
    END IF;
END $$;

-- COPY occurs after sale has removed the live ownership mapping. Preserve
-- both defense roles and the fast path for moves and terminal status.
INSERT INTO structs.struct_lifecycle(chain_id,block_height,phase,tx_index,msg_index,event_index,
    block_time,struct_id,action,status,detail)
VALUES ('structstestnet-111',4796000,2,0,0,4,now(),'5-99082480','shipOut',384,
    '{"playerId":"1-99082480","structId":"5-99082480"}');
DELETE FROM structs.player_object WHERE object_id='5-99082480';
INSERT INTO structs.planet_activity(time,seq,planet_id,block_height,category,detail)
VALUES (now(),2,'2-99082480',4796000,'struct_move','{"struct_id":"5-99082480"}'),
       (now(),3,'2-99082480',4796000,'struct_defense_remove',
         '{"defender_struct_id":"5-99082480","protected_struct_id":"5-99082481"}'),
       (now(),4,'2-99082480',4796000,'struct_status','{"struct_id":"5-99082480","status":384}');

DO $$
BEGIN
    IF structs.object_owner('5-99082480') IS NOT NULL
       OR (SELECT array_agg(role ORDER BY seq) FROM structs.planet_activity_player
           WHERE time=now() AND planet_id='2-99082480' AND player_id='1-99082480')
           IS DISTINCT FROM ARRAY['defender','owner','defender','owner']
       OR (SELECT count(*) FROM structs.planet_activity_player
           WHERE time=now() AND planet_id='2-99082480' AND player_id='1-99082481' AND role='protected')<>2
       OR EXISTS (SELECT FROM structs.planet_activity_player_reconcile(false,interval '1 minute')
                  WHERE planet_id='2-99082480') THEN
        RAISE EXCEPTION 'sold hull leaked into current ownership or lost activity attribution';
    END IF;
    DELETE FROM structs.planet_activity_player
    WHERE time=now() AND planet_id='2-99082480' AND player_id='1-99082480';
    PERFORM structs.planet_activity_player_backfill(now(),now()+interval '1 microsecond');
    IF (SELECT count(*) FROM structs.planet_activity_player
        WHERE time=now() AND planet_id='2-99082480' AND player_id='1-99082480')<>4 THEN
        RAISE EXCEPTION 'sold hull attribution could not be rebuilt';
    END IF;
END $$;
RESET ROLE;

-- One legacy owner expands past the safety budget. A separate stale cache
-- row is removed only by a full diff, so it distinguishes the two paths.
INSERT INTO structs.struct(id,index,owner,is_destroyed)
SELECT '5-'||i,i,'1-99082482',true FROM generate_series(99083000,99085000) i;
DELETE FROM structs.api_work_dirty;
INSERT INTO structs.api_work_dirty(kind,id) VALUES ('player','1-99082482');
INSERT INTO structs.api_work(category,object_id,target_id) VALUES ('BUILD','5-99082483','5-99082483');
SET LOCAL ROLE structs_indexer;
SELECT * FROM structs.api_work_refresh(4795999,now());
DO $$
BEGIN
    IF EXISTS (SELECT FROM structs.api_work WHERE target_id='5-99082483') THEN
        RAISE EXCEPTION 'expanded target budget did not force a full diff';
    END IF;
END $$;
RESET ROLE;

-- The v0.24 owner has no active job. A player ore change can no longer
-- fan out to the retired hulls. Only the explicitly dirty row is evicted.
INSERT INTO structs.production_clock VALUES
    (true,'structstestnet-111',4796000,to_timestamp(1728000000),20000,1,86400,3,6,1,0);
INSERT INTO structs.api_work_dirty(kind,id) VALUES ('player','1-99082482'),('struct','5-99082484');
INSERT INTO structs.api_work(category,object_id,target_id)
VALUES ('BUILD','5-99082483','5-99082483'),('BUILD','5-99082484','5-99082484');
SET LOCAL ROLE structs_indexer;
SELECT * FROM structs.api_work_refresh(4796000,now());
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM structs.api_work WHERE target_id='5-99082483')
       OR EXISTS (SELECT FROM structs.api_work WHERE target_id='5-99082484')
       OR EXISTS (SELECT FROM structs.api_work_dirty) THEN
        RAISE EXCEPTION 'owner invalidation touched unrelated hulls or missed a direct target';
    END IF;
END $$;
RESET ROLE;

-- The keeper stops before inspecting ore or raid state for a missing,
-- destroyed or unfinished rig, even if the player has ore on hand.
INSERT INTO structs.player(id,primary_address,planet_id) VALUES ('1-99082485','work-flags','2-99082485');
INSERT INTO structs.planet(id,owner,status,location_list_start,map)
VALUES ('2-99082485','1-99082485','active','9-99082485','{"land":["5-99082485"]}');
INSERT INTO structs.grid(id,object_id,object_type,attribute_type,val)
VALUES ('0-1-99082485','1-99082485','player','ore',1);
INSERT INTO structs.production_slot(player_id,kind,attempt,solved_day,has_solved,progress,snapshot_load,source_height)
VALUES ('1-99082485',2,0,0,false,0,25000,4796000);
INSERT INTO structs.struct_type(id,category,planetary_refinery) VALUES (99082485,'planet','oreRefinery');
INSERT INTO structs.struct(id,index,type,owner,location_type,location_id,operating_ambit,slot,is_destroyed)
VALUES ('5-99082485',99082485,99082485,'1-99082485','planet','2-99082485','land',0,false),
       ('5-99082486',99082486,99082485,'1-99082485','planet','2-99082485','land',1,true),
       ('5-99082487',99082487,99082485,'1-99082485','planet','2-99082485','land',2,false);
INSERT INTO structs.struct_attribute(id,object_id,object_type,attribute_type,val)
VALUES ('1-5-99082485','5-99082485','struct','status',3),
       ('1-5-99082486','5-99082486','struct','status',35),
       ('1-5-99082487','5-99082487','struct','status',1);
DO $$
BEGIN
    IF (SELECT array_agg(activation_blocker ORDER BY activation_blocker)
          FROM view.production WHERE player_id='1-99082485' AND NOT has_ore AND NOT under_raid)
        IS DISTINCT FROM ARRAY['building','destroyed','unbound']
       OR NOT EXISTS (SELECT FROM view.production WHERE struct_id='5-99082485' AND has_ore AND under_raid) THEN
        RAISE EXCEPTION 'incorrect early production flags';
    END IF;
END $$;
ROLLBACK;
