-- Revert structs-pg:v024-work from pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog;
DO $$
DECLARE rel text;
BEGIN
    IF EXISTS (SELECT FROM structs.production_clock) OR EXISTS (SELECT FROM structs.production_slot)
       OR EXISTS (SELECT FROM structs.work_opening) THEN
        RAISE EXCEPTION 'cannot revert v024 work after ingestion';
    END IF;
    FOREACH rel IN ARRAY ARRAY['work_live','player','struct','struct_status','planet'] LOOP
        EXECUTE format('CREATE OR REPLACE VIEW view.%I AS %s',rel,
            pg_get_viewdef(format('view.%I','v023_'||rel)::regclass));
        EXECUTE format('DROP VIEW view.%I','v023_'||rel);
    END LOOP;
END
$$;
CREATE OR REPLACE VIEW view.grid AS SELECT * FROM structs.grid;
DROP FUNCTION structs.production_progress_valid(numeric,numeric,boolean,integer,bigint,integer);
DROP VIEW view.work_history,view.work_v024,view.struct_status_v024;
DROP VIEW view.timed_opening,view.production,view.struct_attribute_effective,view.planet_attribute_effective;
DROP FUNCTION structs.production_job_valid(structs.production_slot,text,bigint,bigint,integer,bigint);
DROP VIEW view.production_window;
DROP FUNCTION structs.timed_target(bigint,bigint,numeric),structs.work_string(text),structs.work_uint64(numeric),structs.raid_range(numeric);
DROP INDEX structs.fleet_away_planet_idx;
DROP TABLE structs.work_opening,structs.production_slot,structs.production_clock;
COMMIT;
