-- Disposable migrated database. Use the correlated lookup from the incremental
-- refresh. A build-only burst should never scan every fleet once per key.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL client_min_messages='warning';
INSERT INTO structs.production_clock VALUES
    (true,'structstestnet-111',4796000,to_timestamp(1728000000),20000,1,86400,3,6,1,0);
INSERT INTO structs.fleet(id,owner,location_type,location_id,status)
SELECT '9-'||i,'1-'||i,'planet','2-'||(i-1),
       CASE WHEN i%100=0 THEN 'away' ELSE 'onStation' END
FROM generate_series(791000,800999) i;
INSERT INTO structs.planet(id,owner,status)
SELECT '2-'||i,'1-'||i,'active' FROM generate_series(791000,800999) i;
INSERT INTO structs.player(id,planet_id,fleet_id,primary_address)
SELECT '1-'||i,'2-'||i,'9-'||i,'owner-'||i FROM generate_series(791000,800999) i;
INSERT INTO structs.struct_type(id,type,category,build_difficulty)
VALUES (790990,'work lookup fixture','fleet',160);
INSERT INTO structs.struct(id,index,type,owner,location_id,location_type,is_destroyed)
SELECT '5-'||i,i,790990,'1-'||i,'9-'||i,'fleet',false FROM generate_series(791000,800999) i;
INSERT INTO structs.struct_attribute(id,object_id,object_type,attribute_type,val)
SELECT '1-5-'||i,'5-'||i,'struct','status',1 FROM generate_series(791000,800999) i
UNION ALL
SELECT '2-5-'||i,'5-'||i,'struct','blockStartBuild',4795900 FROM generate_series(791000,800999) i;
INSERT INTO structs.work_opening
SELECT '5-'||i,4795900,decode(repeat('aa',32),'hex') FROM generate_series(791000,800999) i;
ANALYZE structs.fleet;
ANALYZE structs.planet;
ANALYZE structs.player;
ANALYZE structs.struct;
ANALYZE structs.struct_type;
ANALYZE structs.struct_attribute;
ANALYZE structs.work_opening;
ANALYZE structs.production_clock;

CREATE TEMP VIEW dirty_builds AS
    SELECT w.* FROM generate_series(791000,791499) i
    CROSS JOIN LATERAL (
        SELECT * FROM view.work_live wk WHERE wk.target_id='5-'||i OFFSET 0
    ) w;
SAVEPOINT baseline;
DROP INDEX structs.fleet_away_planet_idx;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM dirty_builds;
ROLLBACK TO baseline;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF) SELECT * FROM dirty_builds;
DO $$
DECLARE plan json;
BEGIN
    EXECUTE 'EXPLAIN (FORMAT JSON) SELECT * FROM dirty_builds' INTO plan;
    IF position('fleet_away_planet_idx' IN plan::text)=0 OR (SELECT count(*) FROM dirty_builds)<>500 THEN
        RAISE EXCEPTION 'expected 500 build targets and indexed visitor lookups';
    END IF;
END $$;
ROLLBACK;
