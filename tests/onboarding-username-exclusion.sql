-- Run against a disposable database after the username-exclusion migration.
BEGIN;
DO $$
DECLARE
    pattern TEXT := '^T[0-9]{6}-?[0-9]{4}([0-9]{2})?$';
    candidate TEXT;
BEGIN
    FOREACH candidate IN ARRAY ARRAY['T2611101234', 'T261110-1234', 'T261110123456', 'T261110-123456'] LOOP
        IF NOT candidate ~ pattern THEN RAISE EXCEPTION 'Expected match: %', candidate; END IF;
    END LOOP;
    FOREACH candidate IN ARRAY ARRAY['t2611101234', 'prefixT2611101234', 'T2611101234suffix', 'T26111012345', ''] LOOP
        IF candidate ~ pattern THEN RAISE EXCEPTION 'Unexpected match: %', candidate; END IF;
    END LOOP;
    BEGIN
        INSERT INTO structs.onboarding_telemetry_username_exclusion (username_regex) VALUES ('[');
        RAISE EXCEPTION 'Invalid regex was accepted';
    EXCEPTION WHEN invalid_regular_expression THEN NULL;
    END;
    BEGIN
        INSERT INTO structs.onboarding_telemetry_username_exclusion (username_regex) VALUES ('');
        RAISE EXCEPTION 'Empty regex was accepted';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END
$$;
ROLLBACK;
