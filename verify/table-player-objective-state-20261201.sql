-- Verify structs-pg:table-player-objective-state-20261201 on pg

BEGIN;

    DO $$
    DECLARE
        expected text[] := ARRAY[
            'player_id',
            'state',
            'revision',
            'created_at',
            'updated_at'
        ];
        col text;
        pk text;
    BEGIN
        FOREACH col IN ARRAY expected
        LOOP
            IF NOT EXISTS (
                SELECT 1
                  FROM information_schema.columns
                 WHERE table_schema = 'structs'
                   AND table_name = 'player_objective_state'
                   AND column_name = col
            ) THEN
                RAISE EXCEPTION 'expected structs.player_objective_state.% to exist', col;
            END IF;
        END LOOP;

        IF NOT EXISTS (
            SELECT 1
              FROM information_schema.columns
             WHERE table_schema = 'structs'
               AND table_name = 'player_objective_state'
               AND column_name = 'state'
               AND data_type = 'jsonb'
               AND is_nullable = 'NO'
        ) THEN
            RAISE EXCEPTION 'structs.player_objective_state.state must be jsonb NOT NULL';
        END IF;

        SELECT string_agg(a.attname, ',' ORDER BY k.ord)
          INTO pk
          FROM pg_constraint c
          JOIN pg_class t ON t.oid = c.conrelid
          JOIN pg_namespace n ON n.oid = t.relnamespace
          JOIN LATERAL unnest(c.conkey) WITH ORDINALITY AS k(attnum, ord) ON TRUE
          JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = k.attnum
         WHERE n.nspname = 'structs'
           AND t.relname = 'player_objective_state'
           AND c.contype = 'p';

        IF pk IS DISTINCT FROM 'player_id' THEN
            RAISE EXCEPTION
                'player_objective_state primary key expected (player_id), got %',
                pk;
        END IF;
    END
    $$;

ROLLBACK;
