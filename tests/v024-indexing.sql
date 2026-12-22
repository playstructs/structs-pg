-- Late data belongs to the committed chain hour. No host-clock snapshots.
BEGIN;
SET LOCAL TIME ZONE 'UTC';
DELETE FROM sync_state.sync_cursor;
DELETE FROM structs.current_block;
DELETE FROM structs.stat_rollup;
UPDATE sync_state.report_progress SET next_hour='2024-10-04 00:00Z',seeded=FALSE,activity_since='2024-10-04 00:00Z';
INSERT INTO structs.current_block(chain,height,tip_height) VALUES ('structstestnet-111',4795999,4795999);
INSERT INTO sync_state.sync_cursor(chain_id,last_height,last_block_hash,last_block_time,status,tip_height)
VALUES('structstestnet-111',4795999,repeat('F',64),'2024-10-04 02:03Z','catching_up',4796005);
INSERT INTO structs.stat_ore(time,object_type,object_index,value,block_height,sample_order) VALUES
('2024-09-01','player',23,17,100,NULL),
('2024-10-03','player',21,25,101,NULL),
('2024-10-04 00:12Z','player',21,14,102,1),
('2024-10-04 00:12Z','player',21,30,102,0),
('2024-10-04 02:00Z','player',21,13,103,0),
('2024-10-04 02:30Z','player',24,12,104,0);
INSERT INTO structs.stat_struct_health(time,object_index,value,block_height,sample_order) VALUES
('2024-09-30',11,5,78,NULL),('2024-10-04 01:10Z',11,0,123,0);
DO $$
BEGIN
    IF structs.stat_rollup_snapshot()<>0 OR structs.reconcile_indexed_activity()<>0
        OR (SELECT seeded FROM sync_state.report_progress) THEN RAISE EXCEPTION 'ran in catch-up'; END IF;
    UPDATE sync_state.sync_cursor SET status='current',tip_height=last_height;
    UPDATE structs.current_block SET height=4795998;
    IF structs.stat_rollup_snapshot()<>0 THEN RAISE EXCEPTION 'published on cursor mismatch'; END IF;
    UPDATE structs.current_block SET height=4795999;
    PERFORM structs.stat_rollup_snapshot();
    IF (SELECT array_agg(ARRAY[sum,population,samples] ORDER BY bucket) FROM structs.stat_rollup
        WHERE metric='ore' AND object_type='player') IS DISTINCT FROM ARRAY[[31,2,2],[31,2,0]]::numeric[] OR
       (SELECT array_agg(ARRAY[sum,population,samples] ORDER BY bucket) FROM structs.stat_rollup
        WHERE metric='struct_health') IS DISTINCT FROM ARRAY[[5,1,0],[0,1,1]]::numeric[] THEN
        RAISE EXCEPTION 'seed, sample ordering or quiet hour totals wrong';
    END IF;
    IF structs.stat_rollup_snapshot()<>0 OR structs.stat_rollup_snapshot('2024-10-04 02:00Z')<>0 THEN
        RAISE EXCEPTION 'repeated work or incomplete hour';
    END IF;
    UPDATE sync_state.sync_cursor SET last_block_time='2024-11-06 03:00Z',last_height=4796001,tip_height=4796001;
    UPDATE structs.current_block SET height=4796001,tip_height=4796001;
    PERFORM structs.stat_rollup_snapshot();
    IF (SELECT next_hour FROM sync_state.report_progress)<>'2024-11-04 02:00Z' THEN
        RAISE EXCEPTION 'unbounded catch-up';
    END IF;
    PERFORM structs.stat_rollup_snapshot();
    IF NOT EXISTS (SELECT FROM structs.stat_rollup WHERE bucket='2024-10-04 02:00Z' AND metric='ore'
                   AND sum=42 AND population=3 AND samples=2)
       OR NOT EXISTS (SELECT FROM structs.stat_rollup WHERE bucket='2024-11-06 02:00Z' AND metric='ore'
                   AND sum=42 AND population=3 AND samples=0) THEN
        RAISE EXCEPTION 'wrong carry or increment across catch-up';
    END IF;
    PERFORM structs.reconcile_indexed_activity();
    IF (SELECT activity_since FROM sync_state.report_progress)<>'2024-11-06 03:00Z' THEN
        RAISE EXCEPTION 'missed late activity';
    END IF;
END $$;
ROLLBACK;
