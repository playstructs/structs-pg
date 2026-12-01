-- Revert structs-pg:role-structs-webapp-20261201-player-objective-state from pg

BEGIN;

    REVOKE SELECT, INSERT, UPDATE
        ON structs.player_objective_state
        FROM structs_webapp;

COMMIT;
