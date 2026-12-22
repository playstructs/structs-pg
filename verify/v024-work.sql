-- Verify structs-pg:v024-work on pg
BEGIN;
SELECT 'structs.fleet_away_planet_idx'::regclass;
SELECT block_time,submicrosecond_nanos FROM structs.production_clock LIMIT 0;
SELECT object_id,player_id,target_id,category,block_start,difficulty_target,location_type,location_id,planet_id FROM view.work_live LIMIT 0;
SELECT status,challenge,work,score_limit,first_legal_height,submission_blocker FROM view.work_v024 LIMIT 0;
SELECT activation_blocker,submission_blocker,attempt,progress,next_step,solved_today,deadline FROM view.production LIMIT 0;
SELECT shipped_in,shipped_out FROM view.struct_status_v024 LIMIT 0;
SELECT phase,tx_index,event_index,action,category,payout FROM view.work_history LIMIT 0;
DO $$
BEGIN
    IF NOT has_table_privilege('structs_indexer','structs.production_slot','INSERT')
       OR NOT has_table_privilege('structs_indexer','structs.production_clock','UPDATE')
       OR NOT has_table_privilege('structs_indexer','structs.work_opening','DELETE')
       OR NOT has_table_privilege('structs_indexer','structs.api_work_dirty','INSERT')
       OR NOT has_table_privilege('structs_webapp','view.work_v024','SELECT')
       OR EXISTS (SELECT FROM pg_class r, LATERAL aclexplode(r.relacl) a
                  WHERE r.oid='structs.production_slot'::regclass
                    AND a.grantee IN (0,'structs_webapp'::regrole::oid)
                    AND a.privilege_type='SELECT') THEN
        RAISE EXCEPTION 'unexpected work projection grants';
    END IF;
    IF NOT structs.production_progress_valid(0,0,false,0,10,3)
       OR NOT structs.production_progress_valid(1,10,true,2,10,3)
       OR structs.production_progress_valid(0,10,true,0,10,3)
       OR structs.production_progress_valid(1,11,true,0,10,3)
       OR structs.production_progress_valid(1,10,true,3,10,3)
       OR structs.production_progress_valid(1,0,false,1,10,3)
       OR structs.production_progress_valid(1,10,false,0,10,3) THEN
        RAISE EXCEPTION 'invalid production slot progress checks';
    END IF;
    IF structs.raid_range(24)<>0 OR structs.raid_range(225)<>175 OR structs.raid_range(226)<>176
       OR NOT EXISTS (SELECT FROM structs.timed_target(1,2,160) WHERE work=0 AND score_limit=0 AND required_bits=256)
       OR NOT EXISTS (SELECT FROM structs.timed_target(1,93,160)
                      WHERE first_legal_height=94 AND work=0 AND score_limit=0 AND required_bits=32)
       OR NOT EXISTS (SELECT FROM structs.timed_target(1,94,160)
                      WHERE first_legal_height=94 AND work=2147483648 AND score_limit=8589934591 AND required_bits=31)
       OR NOT EXISTS (SELECT FROM structs.timed_target(1,161,160)
                      WHERE work=16 AND score_limit=1152921504606846975 AND required_bits=4) THEN
        RAISE EXCEPTION 'invalid timed work pricing';
    END IF;
END
$$;
ROLLBACK;
