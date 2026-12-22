-- Verify structs-pg:v024-signer-depot on pg
BEGIN;
DO $$
DECLARE fn regprocedure;
BEGIN
    FOREACH fn IN ARRAY ARRAY[
        'signer.tx_fleet_depot_update_listing(varchar,varchar,numeric,numeric,numeric,numeric)'::regprocedure,
        'signer.tx_substation_fleet_depot_connect(varchar,varchar,varchar)'::regprocedure,
        'signer.tx_substation_fleet_depot_disconnect(varchar,varchar,varchar)'::regprocedure,
        'signer.tx_fleet_depot_buy(varchar,varchar,numeric,varchar,numeric,varchar,numeric)'::regprocedure,
        'signer.tx_fleet_depot_import(varchar,varchar,numeric,varchar,numeric,varchar,numeric)'::regprocedure,
        'signer.tx_fleet_depot_sell(varchar,varchar,varchar,varchar,numeric,numeric,varchar,varchar)'::regprocedure,
        'signer.tx_fleet_depot_sabotage(varchar,varchar,numeric)'::regprocedure,
        'signer.tx_vault_send(varchar,varchar,varchar,numeric,varchar)'::regprocedure,
        'signer.tx_vault_ibc_transfer(varchar,varchar,varchar,varchar,numeric,varchar,numeric,numeric,numeric,varchar)'::regprocedure
    ] LOOP
        IF NOT EXISTS (SELECT FROM pg_proc p WHERE p.oid=fn AND p.prosecdef
                 AND array_to_string(p.proconfig,',') LIKE '%search_path=pg_catalog, pg_temp%')
           OR NOT has_function_privilege('structs_webapp',fn,'EXECUTE')
           OR EXISTS (SELECT FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                      WHERE p.oid=fn AND a.grantee NOT IN (p.proowner,'structs_webapp'::regrole))
        THEN RAISE EXCEPTION 'unexpected signer entry point or grants for %',fn; END IF;
    END LOOP;
    FOREACH fn IN ARRAY ARRAY[
        'signer.v024_depot_check(signer.tx,varchar,boolean)'::regprocedure,
        'signer.v024_ship_check(text,int,text,int,text)'::regprocedure,
        'signer.v024_sell_header(text,bigint)'::regprocedure,
        'signer.v024_sale_available(view.fleet_depot,view.fleet_depot_listing,numeric)'::regprocedure,
        'signer.v024_sell_receipt(text,text,int,text,text,text)'::regprocedure,
        'signer.v024_vault_check(signer.tx,varchar)'::regprocedure,
        'signer.v024_vault_source(varchar)'::regprocedure,
        'signer.v024_vault_funded(text,text,numeric)'::regprocedure,
        'signer.v024_depot_uint(text,boolean)'::regprocedure
    ] LOOP
        IF EXISTS (SELECT FROM pg_proc p, LATERAL aclexplode(coalesce(p.proacl,acldefault('f',p.proowner))) a
                   WHERE p.oid=fn AND a.grantee<>p.proowner)
        THEN RAISE EXCEPTION 'internal helper is exposed: %',fn; END IF;
    END LOOP;
    IF signer.v024_vault_source('1-990940') IS DISTINCT FROM 'structs1ngycd5dcy66j89rdxd4r4le34hcu7pvel588em'
       OR signer.v024_vault_source('0-2') IS DISTINCT FROM 'structs13p5sn0qap8vx2ysgmfnjmss47evku9tfpqjqn8'
       OR signer.v024_vault_source('12-2') IS NOT NULL OR signer.v024_vault_source('1-01') IS NOT NULL THEN
        RAISE EXCEPTION 'unexpected ordinary vault derivation';
    END IF;
    IF NOT signer.v024_depot_uint('18446744073709551615') OR signer.v024_depot_uint('18446744073709551616')
       OR signer.v024_depot_uint('01') OR signer.v024_depot_uint('0') THEN
       RAISE EXCEPTION 'unexpected unsigned integer validation';
    END IF;
END $$;
ROLLBACK;
