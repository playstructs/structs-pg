-- Verify structs-pg:v024-signer-registration
BEGIN;
DO $$
DECLARE f regprocedure;
BEGIN
    FOREACH f IN ARRAY ARRAY[
        'signer.account_registration_ready_v022(integer,integer)'::regprocedure,
        'signer.registration_failed_v022(integer)'::regprocedure,
        'signer.renew_account_registration_v022(integer,integer,varchar,jsonb)'::regprocedure
    ] LOOP
        IF NOT has_function_privilege('structs_tsa',f,'EXECUTE') OR NOT EXISTS (
            SELECT FROM pg_proc WHERE oid=f AND prosecdef AND proconfig @> ARRAY['search_path=pg_catalog, pg_temp']
        ) THEN RAISE EXCEPTION 'unexpected worker function settings for %',f; END IF;
    END LOOP;
    IF NOT EXISTS (SELECT FROM pg_proc WHERE oid='signer.registration_failed_v022(integer)'::regprocedure
                   AND strpos(prosrc,'signer.v024_retirement')>0)
        OR (SELECT count(*) FROM pg_proc WHERE oid IN (
                'signer.account_registration_ready_v022(integer,integer)'::regprocedure,
                'signer.account_registration_guard_v022()'::regprocedure,
                'signer.create_address_registration_v022'::regproc::oid
            ) AND strpos(prosrc,'signer.protocol_at')>0)<>3
        OR signer.registration_failed_v022(NULL) IS NOT FALSE THEN
        RAISE EXCEPTION 'incomplete managed registration transition';
    END IF;
END $$;
ROLLBACK;
