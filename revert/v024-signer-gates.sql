-- Revert structs-pg:v024-signer-gates
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog,pg_temp;
DO $$
BEGIN
    IF EXISTS(SELECT FROM sync_state.v024_contract) OR EXISTS(SELECT FROM signer.v024_work_request)
       OR EXISTS(SELECT FROM signer.v024_retirement)
       OR EXISTS (SELECT FROM signer.tx WHERE prepared_height>=4796000 AND chain_id='structstestnet-111') THEN
        RAISE EXCEPTION 'cannot undo signer gates after the execution boundary';
    END IF;
END $$;
CREATE OR REPLACE FUNCTION signer.authorized_accounts_v022(_tx_id integer)
 RETURNS TABLE(account_id integer, address character varying, status structs.signer_account_status)
 LANGUAGE sql
 STABLE
AS $function$
    SELECT a.id,a.address,a.status
    FROM signer.tx t
    JOIN signer.role r ON r.player_id=t.requested_player_id AND r.status='ready'
    JOIN signer.account a ON a.role_id=r.id
    JOIN structs.player_address pa ON pa.address=a.address AND pa.status='approved'
        AND pa.player_id=t.requested_player_id
    WHERE t.id=_tx_id AND t.contract='v022-1' AND t.command<>'player-resume'
      AND CASE WHEN t.command::text LIKE 'guild-membership-%'
          THEN signer.MEMBERSHIP_CONTEXT_CHECK(t.id,a.address) ELSE TRUE END
      AND CASE WHEN t.command::text LIKE 'allocation-%' OR (t.command::text LIKE 'substation-%'
          AND t.command NOT IN ('substation-update-name','substation-update-pfp'))
          THEN EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id
              AND rule.check_type='energy' AND rule.object_id=t.object_id) ELSE TRUE END
      AND CASE WHEN t.command IN ('player-update-name','player-update-pfp','player-update-pfp-cr-attributes',
          'planet-update-name','substation-update-name','substation-update-pfp')
          THEN signer.COSMETIC_CONTEXT_CHECK(t.id) AND EXISTS (SELECT 1 FROM signer.tx_authority rule
              WHERE rule.tx_id=t.id AND rule.object_id=t.args->>0 AND rule.check_type IN ('ugc','energy')) ELSE TRUE END
      AND (t.command<>'address-register' OR signer.REGISTRATION_CONTEXT_CHECK(t.id))
      AND (t.command NOT IN ('address-revoke','player-update-primary-address') OR signer.ADDRESS_MANAGEMENT_CHECK(t.id))
      AND EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id)
      AND NOT EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id
          AND (CASE WHEN rule.check_type='registered' THEN
              rule.object_id=t.requested_player_id AND signer.REGISTERED_REACTOR_CHECK(t.id,a.address)
          WHEN rule.check_type='ugc' THEN
              rule.object_id=t.args->>0 AND signer.UGC_PERMISSION_CHECK(a.address,rule.object_id)
          WHEN rule.check_type='station-connection' THEN signer.STATION_CONNECTION_CHECK(a.address,rule.object_id)
          WHEN rule.check_type='energy' THEN
              rule.object_id=t.object_id AND signer.ENERGY_CONTEXT_CHECK(t.id,a.address)
          WHEN rule.check_type IN ('permission-address','permission-object') THEN
              signer.PERMISSION_MUTATION_CHECK(a.address,rule.check_type,rule.object_id,
                  rule.subject_id,rule.operation,rule.permission)
          ELSE signer.TRANSACTION_AUTHORITY_CHECK(a.address,t.requested_player_id,
              rule.check_type,rule.object_id,rule.permission) END) IS DISTINCT FROM TRUE);
$function$;
DROP INDEX signer.signer_tx_v024_retirement_idx;
DROP VIEW signer.v024_submission_effect;
DROP TRIGGER v024_request_guard ON signer.tx;
DROP FUNCTION signer.v024_request_guard(), signer.v024_signing_context(integer,integer), signer.v024_account_allowed(integer,integer),
    signer.v024_retire_pending(), signer.v024_release_unsigned(integer,uuid), signer.v024_work_state(signer.tx,boolean),
    signer.v024_work_category(text),signer.v024_depot_command(text);
DROP TABLE signer.v024_retirement_cursor, signer.v024_work_request, signer.v024_retirement;
COMMIT;
