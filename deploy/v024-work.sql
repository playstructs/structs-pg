-- Deploy structs-pg:v024-work to pg
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL search_path=pg_catalog;

-- Empty until the upgrade's EventProductionDay. Never use wall time, the tip,
-- or the previous cursor to select a window during block application.
CREATE TABLE structs.production_clock (
    singleton boolean PRIMARY KEY CHECK (singleton),
    chain_id text NOT NULL CHECK (chain_id='structstestnet-111'),
    height bigint NOT NULL CHECK (height>=4796000),
    block_time timestamptz NOT NULL,
    day bigint NOT NULL CHECK (day>=0),
    version integer NOT NULL CHECK (version=1),
    window_seconds bigint NOT NULL CHECK (window_seconds BETWEEN 1 AND 4294967295),
    mine_steps integer NOT NULL CHECK (mine_steps BETWEEN 1 AND 255),
    refine_steps integer NOT NULL CHECK (refine_steps BETWEEN 1 AND 255),
    work bigint NOT NULL CHECK (work BETWEEN 1 AND 17592186044416),
    required_bits integer NOT NULL CHECK (required_bits BETWEEN 0 AND 44),
    -- PostgreSQL timestamps retain microseconds. IBC deadlines use nanoseconds.
    submicrosecond_nanos smallint NOT NULL DEFAULT 0 CHECK (submicrosecond_nanos BETWEEN 0 AND 999)
);

-- Both owner slots survive a lost rig. Expired jobs remain here until the
-- chain itself releases their draw or replaces them with a new attempt.
CREATE TABLE structs.production_slot (
    player_id varchar NOT NULL,
    kind smallint NOT NULL CHECK (kind IN (1,2)),
    struct_id varchar,
    planet_id varchar,
    attempt numeric NOT NULL CHECK (attempt BETWEEN 0 AND 18446744073709551615 AND attempt=trunc(attempt)),
    solved_day numeric NOT NULL CHECK (solved_day BETWEEN 0 AND 18446744073709551615 AND solved_day=trunc(solved_day)),
    has_solved boolean NOT NULL,
    progress integer NOT NULL CHECK (progress BETWEEN 0 AND 255),
    snapshot_load numeric NOT NULL CHECK (snapshot_load BETWEEN 0 AND 18446744073709551615 AND snapshot_load=trunc(snapshot_load)),
    source_height bigint NOT NULL CHECK (source_height>=4796000),
    job_day bigint CHECK (job_day>=0),
    start_height bigint CHECK (start_height BETWEEN 1 AND source_height),
    start_seconds bigint CHECK (start_seconds>=0),
    start_nanos integer CHECK (start_nanos BETWEEN 0 AND 999999999),
    draw numeric CHECK (draw BETWEEN 0 AND 18446744073709551615 AND draw=trunc(draw)),
    step integer CHECK (step BETWEEN 1 AND 255),
    work bigint CHECK (work BETWEEN 1 AND 17592186044416),
    header bytea CHECK (octet_length(header)=32),
    challenge bytea CHECK (octet_length(challenge)=32),
    version integer CHECK (version=1),
    PRIMARY KEY (player_id,kind),
    CHECK (num_nonnulls(job_day,start_height,start_seconds,start_nanos,draw,step,work,header,challenge,version) IN (0,10)),
    CHECK (job_day IS NULL OR (attempt>0 AND struct_id IS NOT NULL AND planet_id IS NOT NULL
        AND player_id ~ '^1-[1-9][0-9]{0,19}$' AND struct_id ~ '^5-[1-9][0-9]{0,19}$'
        AND planet_id ~ '^2-[1-9][0-9]{0,19}$'
        AND greatest(substr(player_id,3)::numeric,substr(struct_id,3)::numeric,substr(planet_id,3)::numeric)
            <=18446744073709551615))
);
CREATE INDEX production_day_players ON structs.production_slot(job_day,player_id) WHERE job_day IS NOT NULL;
CREATE INDEX production_struct ON structs.production_slot(struct_id) WHERE struct_id IS NOT NULL;

CREATE TABLE structs.work_opening (
    target_id varchar PRIMARY KEY,
    start_height bigint NOT NULL CHECK (start_height>0),
    header bytea NOT NULL CHECK (octet_length(header)=32)
);
REVOKE ALL ON structs.production_clock, structs.production_slot, structs.work_opening FROM PUBLIC, structs_webapp;
GRANT SELECT, INSERT, UPDATE ON structs.production_clock, structs.production_slot TO structs_indexer;
GRANT SELECT, INSERT, UPDATE, DELETE ON structs.work_opening TO structs_indexer;

CREATE VIEW view.production_window AS
SELECT chain_id,height,block_time,day,version,window_seconds,mine_steps,refine_steps,
       (day+1)::numeric*window_seconds AS deadline,work,required_bits,
       div(18446744073709551615::numeric,work) AS score_limit
FROM structs.production_clock;

CREATE FUNCTION structs.work_string(v text) RETURNS bytea
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path=pg_catalog AS $$
    SELECT int2send(octet_length(v)::smallint)||convert_to(v,'UTF8')
$$;

-- Attempts may exceed signed bigint. Encode the two unsigned halves
-- separately in the v1 preimage.
CREATE FUNCTION structs.work_uint64(v numeric) RETURNS bytea
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path=pg_catalog AS $$
    SELECT decode(lpad(to_hex(div(v,4294967296)::bigint),8,'0') ||
                  lpad(to_hex(mod(v,4294967296)::bigint),8,'0'),'hex')
$$;

-- ProductionCache.inspect checks both slots before applying any draw
-- adjustment, including progress retained after a booking is released.
CREATE FUNCTION structs.production_progress_valid(attempt numeric,solved_day numeric,has_solved boolean,
                                                 progress integer,clock_day bigint,required integer)
RETURNS boolean LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path=pg_catalog AS $$
    SELECT solved_day<=clock_day AND progress<required
       AND CASE WHEN has_solved THEN attempt>0 ELSE solved_day=0 AND progress=0 END
$$;

-- Check the original job day, including for bookings awaiting lazy settlement.
-- Only a current-day job must use the current work parameter.
CREATE FUNCTION structs.production_job_valid(s structs.production_slot,chain text,clock_day bigint,
                                            seconds bigint,required integer,current_work bigint)
RETURNS boolean LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path=pg_catalog AS $$
    SELECT s.job_day IS NOT NULL AND s.start_seconds/seconds=s.job_day
       AND NOT (s.has_solved AND s.solved_day=s.job_day)
       AND s.step=1+CASE WHEN s.has_solved AND s.solved_day+1=s.job_day THEN s.progress ELSE 0 END
       AND s.step<=required AND (s.job_day<>clock_day OR s.work=current_work)
       AND s.challenge=sha256(convert_to('structs/production/v1','UTF8')||structs.work_string(chain)||
                        set_byte('\x00'::bytea,0,s.kind)||structs.work_string(s.player_id)||
                        structs.work_string(s.planet_id)||structs.work_string(s.struct_id)||
                        int8send(s.job_day)||set_byte('\x00'::bytea,0,s.step)||structs.work_uint64(s.attempt)||
                        int8send(s.start_height)||int8send(s.work)||s.header)
$$;

-- The raw rows are needed for replay and settlement. Only the player load
-- read changes. Check both draws before discounting either expired job.
CREATE OR REPLACE VIEW view.grid AS
SELECT g.id,g.attribute_type,g.object_type,g.object_index,g.object_id,
    CASE WHEN g.attribute_type='structsLoad' AND g.object_type='player'
          AND EXISTS (SELECT FROM structs.production_clock)
    THEN (SELECT CASE WHEN count(*)=0 THEN g.val
                 WHEN NOT bool_and(structs.production_progress_valid(
                          s.attempt,s.solved_day,s.has_solved,s.progress,c.day,
                          CASE s.kind WHEN 1 THEN c.mine_steps ELSE c.refine_steps END))
                   OR sum(s.draw)+25000>g.val OR bool_or(
                      s.job_day>c.day OR u.owner IS DISTINCT FROM s.player_id OR
                      u.location_id IS DISTINCT FROM s.planet_id OR u.location_type IS DISTINCT FROM 'planet' OR
                      u.is_destroyed IS TRUE OR t.passive_draw_p IS DISTINCT FROM s.draw OR
                      t.category IS DISTINCT FROM 'planet' OR t.movable IS TRUE OR
                      coalesce(t.power_generation,'') NOT IN ('','noPowerGeneration') OR
                      coalesce(t.planetary_defenses,'') NOT IN ('','noPlanetaryDefense') OR
                      coalesce(t.ore_reserve_defenses,'') NOT IN ('','noOreReserveDefenses') OR
                      (CASE WHEN t.planetary_mining='oreMiningRig' AND
                                 coalesce(t.planetary_refinery,'') IN ('','noPlanetaryRefinery') THEN 1
                            WHEN t.planetary_refinery='oreRefinery' AND
                                 coalesce(t.planetary_mining,'') IN ('','noPlanetaryMining') THEN 2 END)
                          IS DISTINCT FROM s.kind OR
                      mod(div(coalesce(a.val,0),2),4)<>3 OR
                      -- Independent evidence from the challenge and the raw planet
                      -- attributes. Repairing one source also requires a live home slot.
                      CASE (coalesce(start_attr.val=s.start_height AND qty_attr.val=1,false)::int
                            +structs.production_job_valid(s,c.chain_id,c.day,c.window_seconds,
                                CASE s.kind WHEN 1 THEN c.mine_steps ELSE c.refine_steps END,c.work)::int)
                          WHEN 2 THEN false
                          WHEN 1 THEN NOT EXISTS (
                              SELECT FROM structs.planet p JOIN structs.player pl ON pl.id=p.owner AND pl.planet_id=p.id
                              WHERE p.id=s.planet_id AND p.owner=s.player_id AND p.status='active'
                                AND u.operating_ambit IN ('land','water','air','space') AND u.slot>=0
                                AND p.map->u.operating_ambit->>u.slot=s.struct_id)
                          ELSE true END) FILTER (WHERE s.job_day IS NOT NULL)
                 THEN 18446744073709551615::numeric
                 ELSE g.val-coalesce(sum(s.draw) FILTER (WHERE s.job_day<c.day),0) END
          FROM structs.production_slot s CROSS JOIN structs.production_clock c
          LEFT JOIN structs.struct u ON s.job_day IS NOT NULL AND u.id=s.struct_id
          LEFT JOIN structs.struct_type t ON t.id=u.type
          LEFT JOIN structs.struct_attribute a ON a.id='1-'||u.id
          LEFT JOIN structs.planet_attribute start_attr ON s.job_day IS NOT NULL AND
              start_attr.id=(CASE s.kind WHEN 1 THEN '12-' ELSE '13-' END)||s.planet_id
          LEFT JOIN structs.planet_attribute qty_attr ON s.job_day IS NOT NULL AND
              qty_attr.id=(CASE s.kind WHEN 1 THEN '14-' ELSE '15-' END)||s.planet_id
          WHERE s.player_id=g.object_id)
    ELSE g.val END AS val, g.updated_at
FROM structs.grid g;
GRANT SELECT ON view.grid TO structs_indexer;

CREATE VIEW view.struct_attribute_effective AS
SELECT a.id,a.object_id,a.object_type,a.sub_index,a.attribute_type,
    CASE WHEN a.attribute_type='status' AND mod(div(a.val,4),2)=1
         AND EXISTS (SELECT FROM structs.production_clock)
         AND EXISTS (
            SELECT FROM structs.struct u JOIN structs.struct_type t ON t.id=u.type
            WHERE u.id=a.object_id AND (t.planetary_mining='oreMiningRig' OR t.planetary_refinery='oreRefinery')
              AND NOT EXISTS (
                SELECT FROM structs.production_slot s JOIN structs.production_clock c ON c.day=s.job_day
                WHERE s.player_id=u.owner AND s.struct_id=u.id AND s.planet_id=u.location_id
                  AND s.kind=CASE WHEN t.planetary_mining='oreMiningRig' THEN 1 ELSE 2 END))
         THEN a.val-4 ELSE a.val END AS val,a.updated_at
FROM structs.struct_attribute a;

CREATE VIEW view.planet_attribute_effective AS
SELECT a.id,a.object_id,a.object_type,a.attribute_type,
    CASE WHEN split_part(a.id,'-',1) IN ('12','13','14','15') AND EXISTS (SELECT FROM structs.production_clock)
         THEN coalesce((
            SELECT CASE WHEN split_part(a.id,'-',1) IN ('12','13') THEN s.start_height ELSE 1 END
            FROM structs.planet p
            JOIN structs.production_slot s ON s.player_id=p.owner AND s.planet_id=p.id
            JOIN structs.production_clock c ON c.day=s.job_day
            WHERE p.id=a.object_id AND s.kind=CASE WHEN split_part(a.id,'-',1) IN ('12','14') THEN 1 ELSE 2 END
         ),0)::numeric ELSE a.val END AS val, a.updated_at
FROM structs.planet_attribute a;

-- Keep the existing view OIDs, grants, column names, lookup joins and
-- dependent objects. The saved definitions also allow an exact pre-H revert.
DO $views$
DECLARE
    rel text;
    src text;
    dst text;
BEGIN
    FOREACH rel IN ARRAY ARRAY['player','struct','struct_status','planet','work_live'] LOOP
        src := pg_get_viewdef(format('view.%I',rel)::regclass);
        EXECUTE format('CREATE VIEW view.%I AS %s','v023_'||rel,src);
        EXECUTE format('REVOKE ALL ON view.%I FROM PUBLIC, structs_webapp','v023_'||rel);
        IF rel='work_live' THEN CONTINUE; END IF;
        dst := CASE rel
            WHEN 'player' THEN replace(src,'structs.grid','view.grid')
            WHEN 'struct_status' THEN replace(src,'structs.struct_attribute','view.struct_attribute_effective struct_attribute')
            WHEN 'struct' THEN replace(replace(src,'structs.struct_attribute sa_status','view.struct_attribute_effective sa_status'),
                                               'structs.planet_attribute pa_','view.planet_attribute_effective pa_')
            WHEN 'planet' THEN regexp_replace(src,'structs[.]planet_attribute pa(1[2345]) ','view.planet_attribute_effective pa\1 ','g')
        END;
        IF dst=src OR (rel='struct' AND (strpos(dst,'view.struct_attribute_effective')=0
                                     OR strpos(dst,'view.planet_attribute_effective')=0)) THEN
            RAISE EXCEPTION 'unexpected v023 definition for view.%',rel;
        END IF;
        EXECUTE format('CREATE OR REPLACE VIEW view.%I AS %s',rel,dst);
    END LOOP;
END
$views$;

CREATE VIEW view.struct_status_v024 AS
SELECT v.*,mod(div(a.val,128),2)>0 AS shipped_in,mod(div(a.val,256),2)>0 AS shipped_out
FROM view.struct_status v JOIN structs.struct_attribute a ON a.id='1-'||v.struct_id;

-- One row per producer, even before its first activation. The second arm
-- also preserves a player's daily lock when that rig no longer exists.
CREATE VIEW view.production AS
WITH bindings AS (
    SELECT u.id AS struct_id,u.owner AS player_id,u.location_id AS planet_id,
           CASE WHEN t.planetary_mining='oreMiningRig' THEN 1 ELSE 2 END AS kind,
           u.slot,u.operating_ambit,u.is_destroyed,coalesce(a.val,0) AS status
    FROM structs.struct u JOIN structs.struct_type t ON t.id=u.type
    LEFT JOIN structs.struct_attribute a ON a.id='1-'||u.id
    WHERE t.planetary_mining='oreMiningRig' OR t.planetary_refinery='oreRefinery'
    UNION ALL
    SELECT NULL::varchar,s.player_id,NULL::varchar,s.kind,NULL,NULL::varchar,FALSE,0
    FROM structs.production_slot s
    WHERE s.struct_id IS NULL OR NOT EXISTS (SELECT FROM structs.struct u WHERE u.id=s.struct_id)
), base AS (
    SELECT b.*,c.chain_id,c.day,c.height,c.deadline,c.work,c.required_bits,c.score_limit,c.version,
           CASE WHEN b.kind=1 THEN c.mine_steps ELSE c.refine_steps END AS required,
           coalesce(s.attempt,0) AS attempt,coalesce(s.solved_day,0) AS solved_day,
           coalesce(s.has_solved,false) AS has_solved,coalesce(s.has_solved AND s.solved_day=c.day,false) AS solved_today,
           CASE WHEN s.has_solved AND c.day BETWEEN s.solved_day AND s.solved_day+1
                     AND (b.struct_id IS NULL OR b.struct_id=s.struct_id) THEN s.progress ELSE 0 END AS progress,
           -- The keeper reads raid and ore flags only on a built, surviving rig.
           b.struct_id IS NOT NULL AND b.is_destroyed IS NOT TRUE
               AND mod(div(b.status,32),2)=0 AND mod(div(b.status,2),2)=1 AS inspect_resources,
           s.struct_id AS bound_id,coalesce(p.location_list_start,'')<>'' AS under_raid,coalesce(g.val,0)>0 AS has_ore,
           coalesce(p.status='active' AND p.owner=b.player_id AND pl.planet_id=b.planet_id
                    AND (p.map->b.operating_ambit->>b.slot::integer)=b.struct_id,false) AS valid_location,
           s.job_day,s.start_height,s.start_seconds,s.start_nanos,s.draw,s.step,s.header,s.challenge,
           coalesce(s.struct_id=b.struct_id AND s.planet_id=b.planet_id AND s.job_day=c.day
                    AND mod(div(b.status,4),2)=1,false) AS booked,
           structs.production_job_valid(s,c.chain_id,c.day,c.window_seconds,
                        CASE s.kind WHEN 1 THEN c.mine_steps ELSE c.refine_steps END,c.work) AS valid_job
    FROM bindings b CROSS JOIN view.production_window c
    LEFT JOIN structs.production_slot s ON s.player_id=b.player_id AND s.kind=b.kind
    LEFT JOIN structs.player pl ON pl.id=b.player_id
    LEFT JOIN structs.planet p ON p.id=b.planet_id
    LEFT JOIN structs.grid g ON g.id='0-'||CASE WHEN b.kind=1 THEN b.planet_id ELSE b.player_id END
), state AS (
    SELECT base.*,
        CASE WHEN struct_id IS NULL THEN CASE WHEN solved_today THEN 'solved_today' ELSE 'unbound' END
             WHEN is_destroyed OR mod(div(status,32),2)=1 THEN 'destroyed'
             WHEN mod(div(status,2),2)=0 THEN 'building'
             WHEN NOT valid_location THEN 'invalid_location'
             WHEN solved_today THEN 'solved_today'
             WHEN bound_id<>struct_id THEN 'bound_elsewhere'
             WHEN booked THEN 'active'
             WHEN NOT has_ore THEN 'no_ore'
             ELSE '' END AS activation_blocker
    FROM base
)
SELECT player_id,struct_id,planet_id,kind,required,progress,solved_today,solved_day,has_solved,attempt,
       CASE WHEN solved_today THEN 0 ELSE progress+1 END AS next_step,
       activation_blocker='active' AS online,activation_blocker,
       CASE WHEN activation_blocker<>'active' THEN 'inactive'
            WHEN under_raid THEN 'under_raid' WHEN NOT has_ore THEN 'no_ore'
            WHEN valid_job IS NOT TRUE OR step<>progress+1 OR step>required THEN 'invalid_challenge'
            WHEN height<=start_height THEN 'activation_block' ELSE '' END AS submission_blocker,
       inspect_resources AND under_raid AS under_raid,inspect_resources AND has_ore AS has_ore,
       false AS power_checked,chain_id,height,day,deadline,work,required_bits,score_limit,version,
       CASE WHEN activation_blocker='active' THEN start_height::numeric+1 END AS first_legal_height,
       CASE WHEN activation_blocker='active' THEN start_height END AS start_height,
       CASE WHEN activation_blocker='active' THEN start_seconds END AS start_seconds,
       CASE WHEN activation_blocker='active' THEN start_nanos END AS start_nanos,
       CASE WHEN activation_blocker='active' THEN draw END AS draw,
       CASE WHEN activation_blocker='active' THEN step END AS step,
       CASE WHEN activation_blocker='active' THEN header END AS header,
       CASE WHEN activation_blocker='active' THEN challenge END AS challenge
FROM state;

-- Exact counterpart to TimedTarget and FirstLegalHeight. Numeric integer
-- powers preserve boundary equality. The gate never uses rounded logs.
CREATE FUNCTION structs.timed_target(p_start bigint,p_height bigint,p_range numeric)
RETURNS TABLE (required_bits integer,work numeric,score_limit numeric,first_legal_height numeric)
LANGUAGE plpgsql IMMUTABLE STRICT PARALLEL SAFE SET search_path=pg_catalog
AS $price$
DECLARE
    age numeric := p_height::numeric-p_start;
    lo numeric;
    hi numeric;
    mid numeric;
    threshold numeric;
BEGIN
    required_bits:=256;
    work:=0;
    score_limit:=0;
    first_legal_height:=0;
    IF p_start>0 AND p_range>=2 AND p_range<=18446744073709551615 AND p_range=trunc(p_range) THEN
        threshold:=power(p_range,225);
        lo:=1; hi:=p_range;
        WHILE lo+1<hi LOOP
            mid:=div(lo+hi,2);
            IF power(mid,252)>=threshold THEN hi:=mid; ELSE lo:=mid; END IF;
        END LOOP;
        IF p_start+hi<=18446744073709551615 THEN first_legal_height:=p_start+hi; END IF;
        IF age>=p_range THEN
            required_bits:=4;
        ELSIF age>=2 THEN
            threshold:=power(age,252);
            lo:=0; hi:=252;
            WHILE lo+1<hi LOOP
                mid:=div(lo+hi,2);
                IF power(p_range,mid)<=threshold THEN lo:=mid; ELSE hi:=mid; END IF;
            END LOOP;
            required_bits:=256-lo;
        END IF;
        IF required_bits<=31 THEN
            work:=trunc(power(2::numeric,required_bits));
            score_limit:=div(18446744073709551615::numeric,work);
        END IF;
    END IF;
    RETURN NEXT;
END
$price$;

CREATE FUNCTION structs.raid_range(displayed numeric) RETURNS numeric
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE SET search_path=pg_catalog AS $$
    SELECT CASE WHEN displayed<25 THEN 0 ELSE displayed-band+div(75*band,100) END
    FROM (SELECT least(displayed-25,200) AS band) b
$$;

-- Each dirty target probes the raid branch, including build targets. Limit
-- that probe to visiting fleets instead of scanning the fleet table per key.
CREATE INDEX fleet_away_planet_idx ON structs.fleet (location_id)
    WHERE status='away' AND location_type='planet';

-- A challenge binds the authenticated opening, never the current height,
-- shield or range. Lengths and integers in the v1 preimage are big-endian.
CREATE VIEW view.timed_opening AS
WITH targets AS (
    SELECT u.id AS object_id,u.owner AS player_id,u.id AS target_id,'BUILD'::text AS category,
           b.val AS block_start,t.build_difficulty::numeric AS work_range,
           u.location_type,u.location_id,CASE WHEN u.location_type='planet' THEN u.location_id END AS planet_id,
           NULL::numeric AS displayed_shield,NULL::varchar AS ahead_id,
           'open' AS state,u.type AS type_id
    FROM structs.struct u JOIN structs.struct_type t ON t.id=u.type
    JOIN structs.struct_attribute a ON a.id='1-'||u.id
    LEFT JOIN structs.struct_attribute b ON b.id='2-'||u.id
    WHERE mod(div(a.val,2),2)=0 AND mod(div(a.val,32),2)=0 AND u.is_destroyed IS NOT TRUE
    UNION ALL
    SELECT f.id,f.owner,p.id,'RAID',b.val,structs.raid_range(coalesce(sh.val,0)),
           'planet'::varchar,p.id,p.id,coalesce(sh.val,0),f.location_list_forward,
           CASE WHEN coalesce(f.location_list_forward,'')<>'' OR f.id IS DISTINCT FROM p.location_list_start THEN 'queued'
                WHEN coalesce(b.val,0)=0 OR EXISTS (
                    SELECT FROM structs.fleet d JOIN structs.struct_attribute a ON a.id='1-'||d.command_struct
                    WHERE d.id=pl.fleet_id AND d.owner=p.owner AND d.status='onStation'
                      AND mod(div(a.val,32),2)=0 AND mod(div(a.val,4),2)=1
                ) THEN 'closed' ELSE 'open' END,NULL
    FROM structs.fleet f JOIN structs.planet p ON p.id=f.location_id
    JOIN structs.player pl ON pl.id=p.owner AND pl.planet_id=p.id
    LEFT JOIN structs.planet_attribute b ON b.id='10-'||p.id
    LEFT JOIN structs.planet_attribute sh ON sh.id='0-'||p.id
    WHERE f.location_type='planet' AND f.status='away' AND f.owner<>p.owner AND p.status='active'
)
SELECT t.object_id,t.player_id,t.target_id,t.category,
       CASE WHEN t.state='open' THEN t.block_start END AS block_start,t.work_range,
       t.location_type,t.location_id,t.planet_id,t.displayed_shield,t.ahead_id,
       c.chain_id,c.height,1 AS proof_version,31 AS opening_bits,
       CASE WHEN t.state<>'open' THEN t.state
            WHEN o.start_height IS NULL OR t.work_range<2 OR t.work_range IS NULL THEN 'invalid'
            ELSE 'open' END AS state,
       CASE WHEN t.state='open' THEN o.header END AS header,
       CASE WHEN t.state='open' AND t.work_range>=2 THEN
            sha256(CASE WHEN t.category='BUILD' THEN convert_to('structs/build/v1','UTF8')
                   ELSE convert_to('structs/raid/v1','UTF8') END ||
                   structs.work_string(c.chain_id) ||
                   CASE WHEN t.category='BUILD' THEN structs.work_string(t.player_id)||structs.work_string(t.object_id)||int8send(t.type_id::bigint)
                        ELSE structs.work_string(t.object_id)||structs.work_string(t.planet_id) END ||
                   int8send(o.start_height)||o.header) END AS challenge
FROM targets t CROSS JOIN structs.production_clock c
LEFT JOIN structs.work_opening o ON o.target_id=t.target_id AND o.start_height=t.block_start AND o.start_height<=c.height;

-- Keep durable rows in the existing nine-column cache, so full, scheduled,
-- incremental and drift refresh all use one source. A height-only change
-- never requires a global rewrite of this table.
CREATE OR REPLACE VIEW view.work_live AS
SELECT * FROM view.v023_work_live WHERE NOT EXISTS (SELECT FROM structs.production_clock)
UNION ALL
SELECT object_id,player_id,target_id,category,block_start,work_range,
       location_type,location_id,planet_id
FROM view.timed_opening WHERE state='open' AND EXISTS (SELECT FROM structs.production_clock)
UNION ALL
SELECT struct_id,player_id,struct_id,CASE WHEN kind=1 THEN 'MINE' ELSE 'REFINE' END,
       start_height::numeric,work::numeric,'planet'::varchar,planet_id,planet_id
FROM view.production WHERE online AND EXISTS (SELECT FROM structs.production_clock);

-- Use this contract for v1 proofs, including blocked production jobs and
-- queued visitors. Only eligible work can be submitted in the indexed block.
CREATE VIEW view.work_v024 AS
SELECT t.object_id,t.player_id,t.target_id,t.category,t.location_type,t.location_id,t.planet_id,
       t.chain_id,t.height,t.proof_version,t.header,t.challenge,t.block_start,t.work_range,t.displayed_shield,t.ahead_id,
       CASE WHEN t.state<>'open' THEN t.state WHEN q.work>0 THEN 'eligible' ELSE 'waiting' END AS status,
       t.opening_bits,coalesce(q.required_bits,0) AS required_bits,coalesce(q.work,0) AS work,
       coalesce(q.score_limit,0) AS score_limit,coalesce(q.first_legal_height,0) AS first_legal_height,
       NULL::numeric AS deadline,NULL::numeric AS attempt,NULL::integer AS step,NULL::text AS submission_blocker
FROM view.timed_opening t
LEFT JOIN LATERAL structs.timed_target(CASE WHEN t.state='open' THEN t.block_start::bigint END,t.height,t.work_range) q ON true
UNION ALL
SELECT struct_id,player_id,struct_id,CASE WHEN kind=1 THEN 'MINE' ELSE 'REFINE' END,'planet'::varchar,planet_id,planet_id,
       chain_id,height,version,header,challenge,start_height::numeric,NULL,NULL,NULL,
       CASE WHEN submission_blocker='' THEN 'eligible' WHEN submission_blocker='activation_block' THEN 'waiting' ELSE 'blocked' END,
       NULL,required_bits,work::numeric,score_limit,first_legal_height,deadline,attempt,step,submission_blocker
FROM view.production WHERE online;

-- Preserve the full typed proof/action metadata, including zero-credit
-- repairs and voluntary depot sales. No raw receipt table grant is needed.
CREATE VIEW view.work_history AS
SELECT chain_id,block_height,block_hash,block_time,phase,tx_index,msg_index,event_index,event_type,
       coalesce(payload->>'action',payload#>>'{production,action}') AS action,
       coalesce(payload#>>'{job,category}',payload#>>'{eventHashSuccessDetail,category}') AS category,
       coalesce(payload#>>'{job,objectId}',payload#>>'{eventHashSuccessDetail,objectId}',
                payload#>>'{production,production,structId}',payload->>'structId') AS object_id,
       (payload#>>'{production,creditedStep}')::integer AS credited_step,
       (payload#>>'{production,payout}')::boolean AS payout,payload
FROM sync_state.v024_event
WHERE event_type IN ('structs.structs.EventWork','structs.structs.EventProduction','structs.structs.EventProductionRepair',
                     'structs.structs.EventHashSuccess','structs.structs.EventProductionOwner','structs.structs.EventProductionDay');

GRANT SELECT ON view.production_window,view.production,view.struct_status_v024,view.work_v024,view.work_history
TO structs_indexer,structs_webapp;
COMMIT;
