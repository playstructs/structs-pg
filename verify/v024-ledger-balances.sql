-- Verify structs-pg:v024-ledger-balances on pg
BEGIN;
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT FROM pg_depend d
        JOIN pg_rewrite rw ON rw.oid=d.objid
        JOIN pg_attribute a ON a.attrelid=d.refobjid AND a.attnum=d.refobjsubid
        WHERE d.classid='pg_rewrite'::regclass AND d.refclassid='pg_class'::regclass
          AND rw.ev_class='view.reactor_inventory'::regclass
          AND d.refobjid='structs.ledger'::regclass AND a.attname='amount_p'
    ) THEN
        RAISE EXCEPTION 'reactor inventory must aggregate base units';
    END IF;
END $$;
ROLLBACK;
