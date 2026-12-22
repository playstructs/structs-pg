-- Verify structs-pg:v024-signer-context
BEGIN;
SELECT last_time,last_id,prefer_join FROM signer.claim_cursor LIMIT 0;
SELECT claim_inventory_id FROM signer.tx LIMIT 0;
DO $$
BEGIN
    IF NOT has_function_privilege('structs_tsa','signer.claim_transaction_v022(uuid,boolean)','EXECUTE')
       OR EXISTS (SELECT FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
          WHERE p.oid='signer.claim_transaction_v022(uuid,boolean)'::regprocedure
            AND a.grantee NOT IN (p.proowner,'structs_tsa'::regrole))
       OR has_function_privilege('structs_tsa','signer.v024_claim_key_ready(signer.tx,text)','EXECUTE')
       OR NOT EXISTS (SELECT FROM pg_proc WHERE oid='signer.claim_transaction_v022(uuid)'::regprocedure
           AND prosecdef AND proconfig @> ARRAY['search_path=pg_catalog, pg_temp']
           AND strpos(prosrc,'signer.claim_transaction_v022(_inventory_id,true)')>0) THEN
        RAISE EXCEPTION 'unexpected signer inventory grants or claim entry point';
    END IF;
    IF (SELECT count(*) FROM pg_proc WHERE pronamespace='signer'::regnamespace AND
        proname IN ('save_signed_transaction_v022','begin_submission_v022','claim_transaction_v022',
        'prepare_role_key_v022','bind_role_key_v022','activate_role_key_v022','request_role_v022',
        'reconcile_local_key_v022','request_account_v022','claim_account_v022','request_pool_account_v022',
        'create_transaction_v022')
        AND strpos(prosrc,'signer.protocol_at')>0
        AND CASE WHEN proname='create_transaction_v022' OR (proname='claim_transaction_v022' AND pronargs=0)
                 THEN NOT prosecdef
                 ELSE prosecdef AND proconfig @> ARRAY['search_path=pg_catalog, pg_temp']
            END)<>13 THEN
        RAISE EXCEPTION 'incomplete signer protocol gates';
    END IF;
END $$;
ROLLBACK;
