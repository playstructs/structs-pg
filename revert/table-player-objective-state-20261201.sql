-- Revert structs-pg:table-player-objective-state-20261201 from pg

BEGIN;

    DROP TABLE IF EXISTS structs.player_objective_state;

COMMIT;
