-- Verify structs-pg:v024-signer-markets on pg
BEGIN;
DO $$
DECLARE f regprocedure;
BEGIN
    IF NOT EXISTS (SELECT FROM pg_index i
                   JOIN pg_attribute h ON h.attrelid=i.indrelid AND h.attnum=i.indkey[0]
                   JOIN pg_attribute a ON a.attrelid=i.indrelid AND a.attnum=i.indkey[1]
                   WHERE i.indexrelid='structs.agreement_expiration_idx'::regclass
                     AND i.indrelid='structs.agreement'::regclass AND i.indisvalid
                     AND h.attname='end_block' AND a.attname='id'
                     AND i.indcollation[1]='pg_catalog."C"'::regcollation)
       OR has_function_privilege('structs_tsa','signer.v024_expiration_has_room(numeric,varchar)','EXECUTE')
       OR EXISTS (SELECT FROM pg_proc p,LATERAL aclexplode(p.proacl) a
                  WHERE p.oid='signer.v024_expiration_has_room(numeric,varchar)'::regprocedure
                    AND a.grantee IN (0,'structs_webapp'::regrole::oid) AND a.privilege_type='EXECUTE') THEN
        RAISE EXCEPTION 'unexpected agreement expiration index or helper grants';
    END IF;
    IF NOT signer.v024_capacity_range(11,20,10) OR signer.v024_capacity_range(11,19,10)
       OR signer.v024_capacity_range(1,10,0)
       OR NOT signer.v024_priority_denoms_valid(ARRAY['uone','utwo'])
       OR signer.v024_priority_denoms_valid(ARRAY['uone','uone'])
       OR signer.v024_priority_denoms_valid(ARRAY['uone',NULL]) THEN
        RAISE EXCEPTION 'v024 provider or wallet validation mismatch';
    END IF;
    FOREACH f IN ARRAY ARRAY[
        'signer.tx_provider_create(varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,numeric,numeric,numeric,varchar,numeric)'::regprocedure,
        'signer.tx_provider_delete(varchar,varchar,integer)'::regprocedure,
        'signer.tx_provider_recover_balance(varchar,varchar)'::regprocedure,
        'signer.tx_address_revoke(varchar,varchar,text[])'::regprocedure,
        'signer.tx_player_send(varchar,varchar,varchar,numeric,varchar,varchar)'::regprocedure,
        'signer.v024_agreement_resize_quote(varchar,numeric)'::regprocedure
    ] LOOP
        IF NOT EXISTS (SELECT FROM pg_proc p, LATERAL aclexplode(p.proacl) a WHERE p.oid=f
                       AND a.grantee='structs_webapp'::regrole AND a.privilege_type='EXECUTE' AND NOT a.is_grantable)
            OR has_function_privilege('structs_tsa',f,'EXECUTE')
            OR NOT EXISTS (SELECT FROM pg_proc WHERE oid=f AND prosecdef
                           AND proconfig @> ARRAY['search_path=pg_catalog, pg_temp']) THEN
            RAISE EXCEPTION 'unexpected grants or unsafe wrapper %',f;
        END IF;
    END LOOP;
    IF has_function_privilege('structs_tsa','signer.v024_markets_check(signer.tx,varchar)','EXECUTE') THEN
        RAISE EXCEPTION 'worker has direct authority override access';
    END IF;
END $$;
ROLLBACK;
