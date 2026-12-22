-- Revert structs-pg:v024-signer-recovery
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;
DO $$
BEGIN
    IF signer.v024_active() OR EXISTS (SELECT FROM signer.v024_proxy_replacement) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting signup recovery';
    END IF;
END $$;
DROP TRIGGER v024_replace_unsent_proxy ON signer.tx_submission;
DROP FUNCTION signer.v024_replace_unsent_proxy();
DROP TABLE signer.v024_proxy_replacement;
COMMIT;
