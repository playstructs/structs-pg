-- Disposable migrated database only. Exercise the sync-state batch writes.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL ROLE structs_indexer;

DO $$
DECLARE
    reserved record;
BEGIN
    IF (SELECT rolsuper FROM pg_roles WHERE rolname=current_user) THEN
        RAISE EXCEPTION 'requires a non-superuser indexer';
    END IF;

    -- Reserve an attack and status pair twice on the same planet.
    FOR batch IN 1..2 LOOP
        INSERT INTO structs.planet_activity_sequence (planet_id, counter)
        VALUES ('2-99082491', 1)
        ON CONFLICT (planet_id) DO UPDATE
        SET counter = planet_activity_sequence.counter + EXCLUDED.counter + 1
        RETURNING planet_id, counter INTO reserved;
        IF reserved.planet_id <> '2-99082491' OR reserved.counter <> 2 * batch - 1 THEN
            RAISE EXCEPTION 'unexpected activity reservation %', reserved;
        END IF;
    END LOOP;

    IF has_table_privilege('structs.planet_activity_sequence', 'DELETE,TRUNCATE')
       OR has_table_privilege('structs.stat_struct_health', 'UPDATE,DELETE,TRUNCATE')
       OR has_table_privilege('structs.stat_struct_status', 'UPDATE,DELETE,TRUNCATE') THEN
        RAISE EXCEPTION 'unexpected indexer activity privileges';
    END IF;
END;
$$;

COPY structs.stat_struct_health (time, object_index, value, block_height, sample_order) FROM STDIN WITH (FORMAT csv);
2026-12-23T20:00:00Z,99082491,0,4795999,0
2026-12-23T20:00:02Z,99082492,0,4796000,0
\.
COPY structs.stat_struct_status (time, object_index, value, block_height, sample_order) FROM STDIN WITH (FORMAT csv);
2026-12-23T20:00:00Z,99082491,35,4795999,0
2026-12-23T20:00:02Z,99082492,163,4796000,0
\.

ROLLBACK;
