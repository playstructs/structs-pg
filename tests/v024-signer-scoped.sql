-- Repeat the existing restricted caller suites at activation with the same
-- grants. Each suite creates and rolls back its own scoped NOLOGIN role.
\set ON_ERROR_STOP on
\set v024_scoped true
\ir v022-signer-registration.sql
\ir v022-signer-permission-mutation.sql
\unset v024_scoped
