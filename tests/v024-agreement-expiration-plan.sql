-- Disposable migrated database. Compare the old unindexed count against
-- the bounded query inside signer.v024_expiration_has_room on the same rows.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO structs.agreement(id,end_block)
SELECT '11-' || (991000000+n),CASE WHEN n<=1024 THEN 4796012 ELSE 4800000+n END
FROM generate_series(1,20000) n;
ANALYZE structs.agreement;

SAVEPOINT baseline;
SET LOCAL enable_indexscan=off;
SET LOCAL enable_indexonlyscan=off;
SET LOCAL enable_bitmapscan=off;
EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*)<256 FROM structs.agreement WHERE end_block=4796012 AND id<>'11-990940';
ROLLBACK TO baseline;

EXPLAIN (ANALYZE, BUFFERS, TIMING OFF)
SELECT count(*)<256 OR bool_or(bucket.id='11-990940')
FROM (
    SELECT id FROM structs.agreement
    WHERE end_block=4796012 ORDER BY id COLLATE "C" LIMIT 256
) bucket;
DO $$
BEGIN
    IF signer.v024_expiration_has_room(4796012,'11-990940') IS NOT FALSE
       OR signer.v024_expiration_has_room(4796012,'11-991000256') IS NOT TRUE
       OR signer.v024_expiration_has_room(4796012,'11-991000257') IS NOT FALSE THEN
        RAISE EXCEPTION 'bounded expiration check disagrees with the seeded byte order';
    END IF;
END $$;
ROLLBACK;
