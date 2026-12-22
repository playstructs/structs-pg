-- Verify structs-pg:v024-readiness on pg
BEGIN;
SELECT protocol, observed_protocol, api_contract, transaction_ready FROM structs.api_readiness();
SELECT 1 / (EXISTS (
    SELECT FROM pg_proc
    WHERE oid='structs.api_readiness(text[])'::regprocedure
      AND prosecdef AND proconfig @> ARRAY['search_path=pg_catalog, pg_temp']
      AND strpos(prosrc,'sync_state.v024_contract')>0
      AND strpos(prosrc,'sync_state.v024_activation_valid')>0
      AND has_function_privilege('structs_indexer','sync_state.v024_activation_valid(text,text)','EXECUTE')
))::int;
ROLLBACK;
