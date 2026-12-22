-- Run in a disposable migrated database. No signing or chain writes.
\set ON_ERROR_STOP on
BEGIN;
\ir fixtures/v022-signer.sql
DELETE FROM structs.production_clock;
DELETE FROM sync_state.v024_contract;
UPDATE sync_state.sync_cursor SET last_height=4795999,tip_height=4795999;
UPDATE sync_state.economy_contract SET last_height=4795999;
UPDATE structs.current_block SET height=4795999,tip_height=4795999;
INSERT INTO structs.api_refresh_state(model,source_height,source_time,refreshed_at,inventory_authority)
SELECT m,4795999,'2026-10-30T00:00:00Z',now(),'ledger'
FROM unnest(ARRAY['guild_bank','leaderboard_player','leaderboard_guild','leaderboard_reactor',
                  'leaderboard_provider','leaderboard_substation','work']) m;
UPDATE structs.api_refresh_state SET source_height=4795999;
INSERT INTO structs.substation(id,owner,deletion_pending) VALUES('4-990940','1-990940',false);
INSERT INTO structs.grid(id,attribute_type,object_id,val) VALUES
 ('2-4-990940','capacity','4-990940',200),('3-4-990940','load','4-990940',120);

DO $$
DECLARE t signer.tx;
BEGIN
    PERFORM signer.tx_provider_create('1-990940','4-990940','ualpha',1,'openMarket',0,0,2,100,1,100);
    SELECT * INTO t FROM signer.tx ORDER BY id DESC LIMIT 1;
    IF NOT signer.v024_markets_check(t,'queuekeya') OR t.flags<>'{"owner-id":"1-990940"}' THEN
        RAISE EXCEPTION 'v023 provider flags changed';
    END IF;
    BEGIN
        PERFORM signer.tx_provider_delete('1-990940','10-990940',1);
        RAISE EXCEPTION 'v024 flag accepted before the upgrade';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM signer.tx_provider_create('1-990940','4-990940','ualpha',1,'openMarket',0,0,2,100,1,100,NULL,10);
        RAISE EXCEPTION 'v024 increment accepted before the upgrade';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
END $$;

UPDATE sync_state.sync_cursor SET last_height=4796000,tip_height=4796000;
UPDATE sync_state.economy_contract SET last_height=4796000;
UPDATE structs.current_block SET height=4796000,tip_height=4796000;
UPDATE structs.api_refresh_state SET source_height=4796000;
INSERT INTO sync_state.v024_contract VALUES ('structstestnet-111',4796000,repeat('A',64),4796000,repeat('A',64));
\ir fixtures/v024-activation.sql
INSERT INTO structs.production_clock VALUES(true,'structstestnet-111',4796000,'2026-10-30T00:00:00Z',20756,1,86400,3,6,1,0);
UPDATE structs.provider SET substation_id='4-990940',rate_denom='ualpha',rate_amount=7,rate_capacity=10,
    collateral_reserve=1000,pending_earnings=0,consumer_cancellation_penalty=0.1,provider_cancellation_penalty=0.25,
    capacity_minimum=2,capacity_maximum=200,duration_minimum=1,duration_maximum=300 WHERE id='10-990940';
UPDATE structs.agreement SET provider_id='10-990940',owner='1-990940',capacity=30,start_block=4795900,
    end_block=4796005 WHERE id='11-990940';
INSERT INTO structs.player_address(address,player_id,status)
VALUES('structs1'||repeat('q',38),'1-990940','approved');
INSERT INTO structs.provider_recovery VALUES('10-991000','1-990940','ualpha','pool1','pool2',4796000);

-- A scoped invoker can claim a revoke with priority denoms without obtaining
-- direct execution on the internal market validators.
SAVEPOINT scoped_revoke;
DELETE FROM signer.tx;
SELECT signer.tx_address_revoke('1-990940','structs1'||repeat('q',38),ARRAY['usale','uguild.0-42']);
CREATE ROLE v024_revoke_caller NOLOGIN NOSUPERUSER;
GRANT USAGE ON SCHEMA signer,structs TO v024_revoke_caller;
GRANT SELECT ON signer.role,signer.tx_authority,structs.player,structs.player_address,
    structs.permission,structs.permission_guild_rank,structs.vault,structs.guild TO v024_revoke_caller;
GRANT SELECT,UPDATE ON signer.tx,signer.account TO v024_revoke_caller;
GRANT EXECUTE ON FUNCTION signer.claim_transaction_v022(),structs.api_readiness(text[]) TO v024_revoke_caller;
SET LOCAL ROLE v024_revoke_caller;
DO $$
BEGIN
    IF has_function_privilege(current_user,'signer.v024_priority_denoms_valid(text[])','EXECUTE')
      OR signer.claim_transaction_v022()#>>'{transaction,command}' IS DISTINCT FROM 'address-revoke' THEN
        RAISE EXCEPTION 'scoped priority-denomination revoke failed';
    END IF;
END $$;
RESET ROLE;
ROLLBACK TO scoped_revoke;

-- Exercising a restricted install needs the existing signer schema grant.
-- On installs with a different wrapper role, exercise ownership instead.
SELECT has_schema_privilege('structs_webapp','signer','USAGE') AS app_can_sign \gset
\if :app_can_sign
SET LOCAL ROLE structs_webapp;
\endif
SELECT signer.tx_provider_create('1-990940','4-990940','ualpha',1,'openMarket',0,0,11,20,1,100,NULL,10);
SELECT signer.tx_provider_delete('1-990941','10-990940',32);
SELECT signer.tx_provider_update_access_policy('1-990941','10-990940','guild-market');
SELECT signer.tx_provider_recover_balance('1-990940','10-991000');
SELECT signer.tx_address_revoke('1-990940','structs1'||repeat('q',38),ARRAY['usale','uguild.0-42']);
SELECT signer.tx_player_send('1-990940','structs1ngycd5dcy66j89rdxd4r4le34hcu7pvel588em',
    'structs1'||repeat('q',38),2,'ualpha','1-990940');
SELECT signer.tx_agreement_open('1-990940','10-990940',12,60);
SELECT signer.tx_agreement_capacity_increase('1-990940','11-990940',10);
SELECT signer.tx_agreement_duration_increase('1-990940','11-990940',11);
RESET ROLE;

-- Open, extension and resize all consume the same global expiration quota.
SAVEPOINT expirations;
INSERT INTO structs.agreement(id,end_block)
SELECT '11-' || (990950000+offset_days*1000+n),4796000+offset_days
FROM unnest(ARRAY[3,12,16]) offset_days CROSS JOIN generate_series(1,255) n;
DO $$
DECLARE opening signer.tx; extension signer.tx;
BEGIN
    SELECT * INTO STRICT opening FROM signer.tx WHERE command='agreement-open';
    SELECT * INTO STRICT extension FROM signer.tx WHERE command='agreement-duration-increase';
    IF signer.v024_markets_check(opening,NULL) IS NOT TRUE
       OR signer.v024_markets_check(extension,NULL) IS NOT TRUE
       OR NOT EXISTS (SELECT FROM signer.v024_agreement_resize_quote('11-990940',40)) THEN
        RAISE EXCEPTION 'refused the last available expiration slot';
    END IF;
    INSERT INTO structs.agreement(id,end_block)
    SELECT '11-' || (990950000+offset_days*1000+256),4796000+offset_days
    FROM unnest(ARRAY[3,12,16]) offset_days;
    IF signer.v024_markets_check(opening,NULL) IS NOT FALSE
       OR signer.v024_markets_check(extension,NULL) IS NOT FALSE
       OR EXISTS (SELECT FROM signer.v024_agreement_resize_quote('11-990940',40)) THEN
        RAISE EXCEPTION 'accepted a new obligation at full expiration capacity';
    END IF;
    -- Legacy overfull buckets use the first 256 IDs in byte order.
    INSERT INTO structs.agreement(id,end_block) VALUES ('11-999999999',4796003);
    IF signer.v024_expiration_has_room(4796003,'11-990953256') IS NOT TRUE
       OR signer.v024_expiration_has_room(4796003,'11-999999999') IS NOT FALSE
       OR signer.v024_expiration_has_room(4796003) IS NOT FALSE THEN
        RAISE EXCEPTION 'overfull expiration bucket ignored the keeper cutoff';
    END IF;
END $$;
ROLLBACK TO expirations;

DO $$
DECLARE t signer.tx; q record; n int := 0;
BEGIN
    FOR t IN SELECT * FROM signer.tx WHERE prepared_height=4796000 LOOP
        n:=n+1;
        IF signer.v024_markets_check(t,NULL) IS NOT TRUE
           OR signer.v024_markets_check(t,CASE t.requested_player_id WHEN '1-990940' THEN 'queuekeya' ELSE 'queuekeyb' END) IS NOT TRUE
           OR NOT EXISTS (SELECT FROM signer.authorized_accounts_v022(t.id)) THEN
            RAISE EXCEPTION 'missing live authority for %',t.command;
        END IF;
    END LOOP;
    IF n<>9 THEN RAISE EXCEPTION 'expected nine v024 requests, got %',n; END IF;

    SELECT * INTO q FROM signer.v024_agreement_resize_quote('11-990940',40);
    IF NOT FOUND OR q.cancelled<>21 OR q.penalty<>3 OR q.refund<>18 OR q.new_duration<>3 OR q.new_end_block<>4796003 THEN
        RAISE EXCEPTION 'resize failed whole-block pricing and ceiling fee';
    END IF;
    IF NOT EXISTS (SELECT FROM signer.v024_agreement_resize_quote('11-990940',50)
                   WHERE new_duration=3 AND penalty=0 AND refund=0 AND cancelled=0) THEN
        RAISE EXCEPTION 'exact resize must not incur a cancellation fee';
    END IF;
    IF EXISTS (SELECT FROM signer.v024_agreement_resize_quote('11-990940',31))
       OR EXISTS (SELECT FROM signer.v024_agreement_resize_quote('11-990940',100)) THEN
        RAISE EXCEPTION 'accepted a partial increment or oversold power';
    END IF;
    SELECT * INTO t FROM signer.tx WHERE command='agreement-open' ORDER BY id DESC LIMIT 1;
    t.args:=jsonb_build_array('10-990940','12','55');
    IF signer.v024_markets_check(t,NULL) THEN RAISE EXCEPTION 'partial increment accepted'; END IF;
    BEGIN
        PERFORM signer.tx_agreement_open('1-990940','10-990940',12,55);
        RAISE EXCEPTION 'request trigger failed to reject a partial increment';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    UPDATE structs.provider SET capacity_minimum=40 WHERE id='10-990940';
    SELECT * INTO t FROM signer.tx WHERE command='agreement-duration-increase' ORDER BY id DESC LIMIT 1;
    IF signer.v024_markets_check(t,'queuekeya') IS NOT TRUE THEN
        RAISE EXCEPTION 'new capacity bounds changed existing extension terms';
    END IF;
    UPDATE structs.provider SET closing=true WHERE id='10-990940';
    IF EXISTS (SELECT FROM signer.tx s WHERE s.command::text LIKE 'agreement-%' AND signer.v024_markets_check(s,NULL)) THEN
        RAISE EXCEPTION 'closing provider admitted a new obligation';
    END IF;
    UPDATE structs.provider SET closing=false,reserve_set_aside=true WHERE id='10-990940';
    IF EXISTS (SELECT FROM signer.tx s WHERE s.command::text LIKE 'agreement-%' AND signer.v024_markets_check(s,NULL)) THEN
        RAISE EXCEPTION 'reserve hold was ignored';
    END IF;
    IF EXISTS (SELECT FROM signer.tx s CROSS JOIN LATERAL signer.authorized_accounts_v022(s.id)
               WHERE s.command::text LIKE 'agreement-%') THEN
        RAISE EXCEPTION 'account selector ignored changed provider state';
    END IF;
    SELECT * INTO t FROM signer.tx WHERE command='provider-delete' ORDER BY id DESC LIMIT 1;
    IF NOT signer.v024_markets_check(t,'queuekeyb') THEN RAISE EXCEPTION 'reserve hold blocked deletion'; END IF;
    SELECT * INTO t FROM signer.tx WHERE command='provider-recover-balance' ORDER BY id DESC LIMIT 1;
    IF signer.v024_markets_check(t,'queuekeyb') OR NOT signer.v024_markets_check(t,'queuerestricted') THEN
        RAISE EXCEPTION 'recovery did not use original owner transfer authority';
    END IF;
    DELETE FROM structs.provider_recovery WHERE provider_id='10-991000';
    IF signer.v024_markets_check(t,'queuekeya') THEN RAISE EXCEPTION 'completed recovery was reused'; END IF;
    IF EXISTS (SELECT FROM signer.authorized_accounts_v022(t.id)) THEN
        RAISE EXCEPTION 'account selector accepted completed recovery';
    END IF;
    BEGIN
        PERFORM signer.tx_address_revoke('1-990940','structs1'||repeat('q',38),ARRAY['ufoo','ufoo']);
        RAISE EXCEPTION 'duplicate priority denoms accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    IF signer.v024_priority_denoms_valid(ARRAY(SELECT 'den'||i FROM generate_series(1,101)i)) THEN
        RAISE EXCEPTION 'oversized sweep list accepted';
    END IF;
    BEGIN
        PERFORM signer.tx_provider_create('1-990940','4-990940','ualpha',1,'openMarket',0,0,11,19,1,100,NULL,10);
        RAISE EXCEPTION 'provider range without whole increment accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM signer.tx_provider_delete('1-990941','10-990940',33);
        RAISE EXCEPTION 'provider batch above 32 accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM signer.tx_player_send('1-990940','structs1ngycd5dcy66j89rdxd4r4le34hcu7pvel588em',
                'structs1'||repeat('q',38),2,'ualpha','1-990941');
        RAISE EXCEPTION 'mismatched source accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
END $$;
ROLLBACK;
