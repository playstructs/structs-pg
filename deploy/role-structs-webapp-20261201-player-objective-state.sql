-- Deploy structs-pg:role-structs-webapp-20261201-player-objective-state to pg
--
-- The webapp creates and merges a player's objective state. It never deletes it.

BEGIN;

    GRANT SELECT, INSERT, UPDATE
        ON structs.player_objective_state
        TO structs_webapp;

COMMIT;
