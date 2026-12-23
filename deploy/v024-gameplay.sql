-- Deploy structs-pg:v024-gameplay to pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog;

-- A sold hull is retired permanently. A later purchase creates another ID.
-- A receipt is immutable even when both live owner lookups have disappeared
-- by the time the block's activity is copied. Never expose a retired owner
-- through structs.object_owner, which is also used for current state.
CREATE UNIQUE INDEX struct_lifecycle_sale_idx ON structs.struct_lifecycle(chain_id,struct_id)
WHERE action='shipOut';

CREATE FUNCTION structs.activity_struct_owner(p_struct_id varchar) RETURNS varchar
LANGUAGE sql STABLE STRICT PARALLEL SAFE AS $$
    SELECT coalesce(structs.object_owner(p_struct_id), (
        SELECT nullif(l.detail->>'playerId','')::varchar
        FROM structs.struct_lifecycle l
        WHERE l.chain_id='structstestnet-111' AND l.block_height>=4796000
          AND l.action='shipOut' AND l.struct_id=p_struct_id
    ))
$$;
GRANT EXECUTE ON FUNCTION structs.activity_struct_owner(varchar) TO structs_indexer;
-- COPY writes the parent activity rows. Attribution backfill and
-- reconciliation read them with the writer's privileges in both eras.
GRANT SELECT, INSERT ON structs.planet_activity TO structs_indexer;

-- Keep trigger identity, grants, all other categories and the fast path.
-- The generic function also serves backfill and reconciliation.
DO $$
DECLARE
    src text;
    patched text;
    field text;
    expr text;
BEGIN
    src:=pg_get_functiondef('structs.planet_activity_attribute()'::regprocedure);
    patched:=replace(src,'structs.object_owner(NEW.detail->>''struct_id'')',
                         'structs.activity_struct_owner(NEW.detail->>''struct_id'')');
    IF src=patched THEN RAISE EXCEPTION 'unexpected planet_activity_attribute definition'; END IF;
    EXECUTE patched;
    src:=pg_get_functiondef('structs.planet_activity_players(structs.grass_category,varchar,jsonb)'::regprocedure);
    FOREACH field IN ARRAY ARRAY['struct_id','defender_struct_id','protected_struct_id'] LOOP
        expr:=format('(p_detail->>%L)',field);
        patched:=replace(src,'structs.object_owner'||expr,'structs.activity_struct_owner'||expr);
        IF src=patched THEN RAISE EXCEPTION 'unexpected activity attribution for %',field; END IF;
        src:=patched;
    END LOOP;
    EXECUTE src;
END $$;

-- api_work_refresh already budgets the raw queue, but even one player or
-- planet can expand to thousands of targets. Bound the distinct result too,
-- before the correlated view probes. A player ore change can only affect
-- booked rigs once production is live. The indexer also marks old and new
-- bookings directly, including the former rig when a slot is released.
DO $$
DECLARE
    src text:=pg_get_functiondef('structs.api_work_refresh(bigint,timestamptz)'::regprocedure);
    patched text;
BEGIN
    patched:=replace(src,'SELECT array_agg(DISTINCT t) INTO v_keys',
                         'SELECT array_agg(t) INTO v_keys FROM (SELECT DISTINCT t');
    IF patched=src THEN RAISE EXCEPTION 'unexpected work target aggregation'; END IF;
    src:=patched;
    patched:=replace(src,$old$WHERE d.kind = 'player'$old$,$new$WHERE d.kind = 'player' AND NOT EXISTS (SELECT FROM structs.production_clock)
                UNION ALL
                SELECT s.struct_id FROM api_work_dirty_tmp d
                  JOIN structs.production_slot s ON s.player_id=d.id
                 WHERE d.kind='player' AND s.job_day IS NOT NULL AND EXISTS (SELECT FROM structs.production_clock)$new$);
    IF patched=src THEN RAISE EXCEPTION 'unexpected work player expansion'; END IF;
    src:=patched;
    patched:=replace(src,') k;',$new$) k LIMIT 2001) budget;
        IF cardinality(v_keys) > 2000 THEN
            RETURN QUERY SELECT * FROM structs.api_work_refresh_full(p_source_height, p_source_time, FALSE);
            RETURN;
        END IF;$new$);
    IF patched=src THEN RAISE EXCEPTION 'unexpected work lookup budget'; END IF;
    EXECUTE patched;
END $$;
COMMIT;
