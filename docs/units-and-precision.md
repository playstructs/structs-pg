# Units and precision conventions

This document describes how numeric columns are scaled across structs-pg. It is a standing schema convention reference for API and UI consumers (webapp, desktop, indexer).

## Two naming patterns

The schema uses two related but distinct patterns depending on the surface:

### Entity views (`view.player`, `view.reactor`, `view.substation`, …)

| Suffix | Meaning | Example |
|--------|---------|---------|
| `*_p` | Chain precision (authoritative) | `load_p` = milliwatts from `grid.val` |
| bare name | Legacy display value | `load` = `floor(load_p / 1000)` |

Legacy display columns are floored and less accurate. Prefer `*_p` when you need full precision or will format client-side.

Conversion is implemented by `structs.UNIT_LEGACY_FORMAT(amount, denom)`:

| Denom | Precision unit | Legacy divisor |
|-------|----------------|----------------|
| `ualpha`, `uguild.*` | micrograms | ÷ 1_000_000 |
| `milliwatt` | milliwatts | ÷ 1_000 |
| `ore` | grams | none (identity) |

Human-readable strings use `structs.UNIT_DISPLAY_FORMAT(amount, denom)` (e.g. `display_load`, `display_alpha_balance`). The unit is picked by the digit count of the precision value, rounded half-up to two decimals with trailing zeros trimmed and no space before the unit (`2.5g`, `6.88KW`):

| Denom | Unit (divisor) by digit count |
|-------|-------------------------------|
| `ualpha` | ≥ 18 `Tg` (10^18) · ≥ 10 `Kg` (10^9) · ≥ 6 `g` (10^6) · ≥ 3 `mg` (10^3) · else `μg` |
| `milliwatt` | ≥ 16 `TW` (10^15) · ≥ 10 `MW` (10^9) · ≥ 6 `KW` (10^6) · ≥ 3 `W` (10^3) · else `mW` |
| `ore` | ≥ 12 `Tg` (10^12) · ≥ 4 `Kg` (10^3) · else `g` |
| `uguild.*` | ≥ 6 display token (10^6) · else base token |

An exact zero always renders in the display unit rather than the base unit: `0g` (not `0μg`), `0W` (not `0mW`), `0<display token>`. A missing value (`NULL`) returns `NULL`, not zero.

Clients that format `*_p` values themselves should use the same table (changes `function-unit-display-format-20260930-fix-ladders` and `function-unit-display-format-20260930-zero-display-unit`).

### Read models (`structs.api_*`, `view.leaderboard_*`)

Bare column names hold **chain precision**, not legacy display values. This matches how leaderboard views were defined before `api_*` tables were added.

| Column style | Meaning |
|--------------|---------|
| bare numeric | precision (ualpha, milliwatt, ore, etc.) |
| `display_*` | human-readable text (views only; not on `api_*` tables) |

**`_p` is not being retrofitted onto `api_*` tables.** Publish the existing column names and document scale on the consumer side. Column comments in PostgreSQL (`COMMENT ON COLUMN`) declare the unit; query with `col_description('structs.api_inventory'::regclass, attnum)`.

## `stat_*.value` units

Every `stat_*` table stores the same raw value written to `grid.val` at event time. The unit depends on the table:

| Table | Unit |
|-------|------|
| `stat_load`, `stat_capacity`, `stat_connection_capacity`, `stat_structs_load`, `stat_power` | milliwatt |
| `stat_fuel` | ualpha (micrograms) |
| `stat_ore` | ore grams (1:1) |
| `stat_connection_count` | count |
| `stat_struct_health` | health points |
| `stat_struct_status` | status integer |

There is no per-row `unit` column; the table name (and column comment) is the contract.

## Inventory sources

Two inventory surfaces exist and serve different roles. Neither is being retired.

| Source | Role | Scale | Denom format |
|--------|------|-------|--------------|
| `structs.api_inventory` | Indexer-maintained current-state for API reads | precision | chain (`ualpha`, `ore`, `uguild.*`) |
| `view.player_inventory` | SQL helper over legacy ledger amounts | legacy floor | stripped (`alpha`, `ore`, `guild.*`) |

**For new public API endpoints:** read `structs.api_inventory` and convert client-side. This preserves sub-gram balances that legacy `floor()` discards.

**For legacy gram display from SQL:** filter `view.player_inventory` on `denom = 'alpha'`.

Do not swap one for the other without converting scale — raw ualpha into a UI expecting grams is a 1_000_000× error.

## Known value correction: `view.player` totals

Sqitch change `view-player-20260901-fix-total-load-capacity` fixes an operator-precedence bug on `total_load` and `total_capacity`:

```sql
-- was (wrong): floor(load + structsLoad / 1000)
-- now (correct): UNIT_LEGACY_FORMAT(load + structsLoad, 'milliwatt')
```

`total_load_p` and `total_capacity_p` were always correct. After deploy, **`total_load` and `total_capacity` drop by roughly 1000×** — that is the correction, not a regression. Consumers that worked around the bug with hand-rolled grid joins can revert to selecting `view.player.total_load` once this change is deployed.

## Reproduce checks

```sql
-- total_load should equal load + structs_load (display), not load + structs_load_p
SELECT count(*) AS players,
       count(*) FILTER (WHERE total_load = load + structs_load) AS consistent
FROM view.player;

-- player_inventory: at most one row per (player_id, denom)
SELECT player_id, denom, count(*)
FROM view.player_inventory
GROUP BY player_id, denom
HAVING count(*) > 1;
```

## Related code

- `deploy/function-unit-display-format.sql` — `UNIT_LEGACY_FORMAT`, `UNIT_DISPLAY_FORMAT`
- `deploy/table-structs-api-read-20260820-current-state.sql` — `api_*` table definitions
- `deploy/comment-units-20260901-api-and-stat.sql` — column comments for API and stat tables
