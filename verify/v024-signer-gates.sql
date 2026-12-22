-- Verify structs-pg:v024-signer-gates
BEGIN;
SELECT tx_id FROM signer.v024_retirement LIMIT 0;
SELECT tx_id,owner_id,challenge,category,step FROM signer.v024_work_request LIMIT 0;
SELECT tx_id,execution_code,indexed_height,event_type,source_channel,sequence,refunded FROM signer.v024_submission_effect LIMIT 0;
DO $$
BEGIN
    IF NOT has_function_privilege('structs_tsa','signer.v024_signing_context(integer,integer)','EXECUTE')
       OR NOT has_function_privilege('structs_tsa','signer.v024_retire_pending()','EXECUTE')
       OR NOT has_function_privilege('structs_tsa','signer.v024_release_unsigned(integer,uuid)','EXECUTE')
       OR EXISTS (SELECT FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
          WHERE p.oid='signer.v024_release_unsigned(integer,uuid)'::regprocedure
            AND a.grantee NOT IN (p.proowner,'structs_tsa'::regrole))
       OR has_function_privilege('structs_tsa','signer.v024_work_state(signer.tx,boolean)','EXECUTE')
       OR to_regclass('signer.signer_tx_v024_retirement_idx') IS NULL
       OR NOT EXISTS(SELECT FROM pg_trigger WHERE tgrelid='signer.tx'::regclass AND tgname='v024_request_guard' AND tgenabled='O')
       OR strpos(pg_get_functiondef('signer.authorized_accounts_v022(integer)'::regprocedure),'v024_account_allowed')=0 THEN
        RAISE EXCEPTION 'missing signer gates or excess grants';
    END IF;
END $$;
ROLLBACK;
