-- Revert structs-pg:v024-signer-markets from pg
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
    IF signer.v024_active() OR EXISTS (
        SELECT FROM signer.tx WHERE command='provider-recover-balance'
            OR flags ?| ARRAY['rate-capacity','batch-size','priority-denoms','from-owner-id']
    ) THEN
        RAISE EXCEPTION 'restore a pre-activation checkpoint before reverting signer market requests';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION signer.ADDRESS_MANAGEMENT_CHECK(_tx_id INTEGER) RETURNS BOOLEAN LANGUAGE sql STABLE AS $BODY$
    SELECT EXISTS (
        SELECT 1 FROM signer.tx t JOIN structs.player_address pa ON pa.address=t.args->>0 AND pa.status='approved'
        JOIN structs.player p ON p.id=pa.player_id
        WHERE t.id=_tx_id AND t.module='structs' AND t.flags='{}'::jsonb
            AND t.args=jsonb_build_array(pa.address)
            AND pa.address ~ '^structs1[ac-hj-np-z02-9]{38}$'
            AND NOT EXISTS (SELECT 1 FROM structs.vault v WHERE v.address=pa.address)
            AND (t.command='player-update-primary-address'
                OR (t.command='address-revoke' AND pa.address IS DISTINCT FROM p.primary_address))
            AND EXISTS (SELECT 1 FROM signer.tx_authority rule WHERE rule.tx_id=t.id
                AND rule.check_type='address-owner' AND rule.object_id=pa.address
                AND rule.permission=CASE WHEN t.command='address-revoke' THEN 8 ELSE 33554431 END
                AND rule.subject_id='' AND rule.operation='')
    );
$BODY$;

DROP FUNCTION signer.tx_provider_create(varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,numeric,numeric,numeric,varchar,numeric),
    signer.tx_provider_delete(varchar,varchar,integer), signer.tx_provider_recover_balance(varchar,varchar),
    signer.tx_address_revoke(varchar,varchar,text[]), signer.tx_player_send(varchar,varchar,varchar,numeric,varchar,varchar),
    signer.v024_markets_check(signer.tx,varchar);
DROP FUNCTION signer.v024_agreement_resize_quote(varchar,numeric);
DROP FUNCTION signer.v024_revoke_flags_valid(integer), signer.v024_priority_denoms_valid(text[]),
    signer.v024_expiration_has_room(numeric,varchar),
    signer.v024_capacity_range(numeric,numeric,numeric), signer.v024_station_available(varchar);
DROP INDEX structs.agreement_expiration_idx;
COMMIT;
