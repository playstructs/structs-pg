-- Deploy structs-pg:table-player-objective-state-20261201 to pg
--
-- One merged objective/journal state document per player (Performance Review).
-- The webapp merges client writes into it (grow-only: every timestamp keeps its
-- earliest value), so rows are never deleted. A support reset increments
-- state->'e' instead.

BEGIN;

    CREATE TABLE structs.player_objective_state (
        player_id   CHARACTER VARYING PRIMARY KEY,
        state       JSONB       NOT NULL DEFAULT '{"v":1,"e":0}'::jsonb,
        revision    INTEGER     NOT NULL DEFAULT 0,
        created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
        CONSTRAINT player_objective_state_is_object
            CHECK (jsonb_typeof(state) = 'object'),
        CONSTRAINT player_objective_state_size
            CHECK (octet_length(state::text) <= 65536)
    );

    COMMENT ON TABLE structs.player_objective_state IS
        'Performance Review objective and Journal state per player, merged grow-only by the webapp.';
    COMMENT ON COLUMN structs.player_objective_state.revision IS
        'Incremented by the webapp each time the merged state changes.';

COMMIT;
