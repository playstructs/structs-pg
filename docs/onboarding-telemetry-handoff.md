# Webapp handoff: onboarding telemetry

Audience: structs-webapp team.

Deployed by `table-onboarding-20261019` and
`role-structs-webapp-20261019-onboarding` in `sqitch.plan`.
`table-onboarding-20261104-replay-catalog` adds the `tutorial-4-replay`
catalog. Nothing here changes a table the webapp already reads.

The webapp writes two tables, both insert-only. A third table is the step
catalog, loaded with the schema when a tutorial version ships. Player stats,
play length, and active or inactive are read from tables that already exist.

## 1. What to record

One session row, written once when the run starts. A run starts at one of:

- signup (`signup.connecting`);
- taking the tutorial from the offer, for a player who finished signup in an
  earlier visit or another tab. The `orientation.tutorial_offer` row is
  written when they choose to take it, not when the offer opens. Opening the
  offer or skipping it in a later visit writes nothing;
- `tutorial.loading`, for a replay of Combat Training from the Account menu.
  Each replay is a new session under `tutorial-4-replay`, started when the
  player confirms Start Tutorial. Cancelling writes nothing.

In the signup tab the offer is recorded when it opens, and a skip there is
recorded.

One progress row each time a signup or tutorial step is reached, and a
second progress row when a tutorial step is skipped. A resent request
inserts nothing: the primary key is already there, so use
`ON CONFLICT DO NOTHING`.

`browser_id` is a random UUID created on first page load and kept in
`localStorage`. `session_id` is a random UUID created when the run starts
and kept in `sessionStorage`, so it survives the tutorial's page reloads
(`TutorialMode.launch()` and `TutorialMode.exit()`). A new tab or a later
visit is a new session. The same `browser_id` ties those sessions together.

There is no player id until signup finishes, and the tutorial runs with no
logged-in session. `player_id` goes only on these `reached` rows:

| Session | Rows carrying `player_id` |
|---|---|
| Signup, then the offer in the same tab | `signup.employee_record` and `orientation.tutorial_offer` |
| Tutorial taken in a later visit or tab | `orientation.tutorial_offer` only |
| Replay (`tutorial-4-replay`) | `tutorial.loading` only |

On `signup.employee_record` it is written only once that step has finished
(the player exists on chain). It is not patched onto the session or onto
earlier progress rows. A player can have many linked sessions: one signup,
any number of tutorials taken in later visits, and one per replay.

The endpoint is unauthenticated, so `player_id` is whatever the client
sends. Treat it as an analytics link, not proof of identity.

`content_version` is a name bumped by hand when the tutorial design changes
(`tutorial-4`). It is not the build sha. The same string is on the session
and on every catalog row for that design. Replays use their own version
(`tutorial-4-replay`) so they never enter the first-run funnel. Each new
tutorial version needs a matching replay catalog. A session whose
`content_version` has no catalog rows is dropped by the webapp.

Do not store the Recovery Key, the display name, a raw user agent, or an IP.
Do not send step duration, click counts, or device fields. Those are not
columns.

## 2. Tables

```sql
CREATE TABLE structs.onboarding_step (
    content_version   CHARACTER VARYING NOT NULL,
    phase             CHARACTER VARYING NOT NULL,  -- 'signup' or 'tutorial'
    step_order        SMALLINT NOT NULL,
    step_key          CHARACTER VARYING NOT NULL,
    previous_step_key CHARACTER VARYING,
    PRIMARY KEY (content_version, phase, step_order),
    UNIQUE (content_version, step_key),
    FOREIGN KEY (content_version, previous_step_key)
        REFERENCES structs.onboarding_step (content_version, step_key)
        DEFERRABLE INITIALLY DEFERRED,
    CHECK (phase IN ('signup', 'tutorial'))
);

CREATE TABLE structs.onboarding_session (
    session_id       UUID PRIMARY KEY,
    browser_id       UUID NOT NULL,
    interface_name   CHARACTER VARYING NOT NULL,
    guild_id         CHARACTER VARYING,
    content_version  CHARACTER VARYING NOT NULL,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE structs.onboarding_progress (
    session_id   UUID NOT NULL REFERENCES structs.onboarding_session (session_id),
    step_key     CHARACTER VARYING NOT NULL,
    kind         CHARACTER VARYING NOT NULL,  -- 'reached' or 'skipped'
    player_id    CHARACTER VARYING,
    recorded_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (session_id, step_key, kind),
    CHECK (kind IN ('reached', 'skipped'))
);

CREATE INDEX onboarding_progress_player_idx
    ON structs.onboarding_progress (player_id)
    WHERE player_id IS NOT NULL;
```

`table-onboarding-20261019` loads the `tutorial-4` catalog.
`table-onboarding-20261104-replay-catalog` loads `tutorial-4-replay`.

`structs_webapp` has `SELECT` and `INSERT` on `onboarding_session` and
`onboarding_progress`, and `SELECT` on `onboarding_step`. No `UPDATE`.

`interface_name` is the same value already used on `mini_game_progress`, for
example `structs-webapp`. `guild_id` is the guild that webapp is running for.
Both are known before signup and are written on the session only.

`onboarding_step` is reference data, one linked list per phase. The first
step of a phase has `previous_step_key` null. Every later step points at the
step before it. Exactly one row lists a given key as its previous, so the
list has a single successor. The webapp does not write this table.

`recorded_at` is the server clock. The latest `recorded_at` for a session is
the last time that session was seen. A session whose latest row is older
than the idle window (the queries below use one day) has stopped.

### Writes

```sql
INSERT INTO structs.onboarding_session
    (session_id, browser_id, interface_name, guild_id, content_version)
VALUES (:session_id, :browser_id, :interface_name, :guild_id, :content_version)
ON CONFLICT (session_id) DO NOTHING;

INSERT INTO structs.onboarding_progress (session_id, step_key, kind)
VALUES (:session_id, :step_key, 'reached')
ON CONFLICT (session_id, step_key, kind) DO NOTHING;

-- the player is known: signup.employee_record or orientation.tutorial_offer
-- (tutorial-4), or tutorial.loading (tutorial-4-replay)
INSERT INTO structs.onboarding_progress (session_id, step_key, kind, player_id)
VALUES (:session_id, :step_key, 'reached', :player_id)
ON CONFLICT (session_id, step_key, kind) DO NOTHING;

-- a skipped tutorial line, or Skip Tutorial on the offer
INSERT INTO structs.onboarding_progress (session_id, step_key, kind)
VALUES (:session_id, :step_key, 'skipped')
ON CONFLICT (session_id, step_key, kind) DO NOTHING;
```

Insert `reached` when the step is shown. Two exceptions, both waits the
player can leave during:

- `signup.employee_record` is inserted when the player exists, not when the
  "confirming your Employee Record" wait starts. Leaving during that wait
  is then "reached `signup.submit`, no `signup.employee_record` row."
- `tutorial.end.ftl_jump` is inserted when the player lands in the real game,
  not when the jump wait starts.

A skipped line still gets its `reached` row (it was shown) plus a `skipped`
row. Skip Tutorial on the offer in the signup tab is `reached` and `skipped`
on `orientation.tutorial_offer`, and no later tutorial key. In a later visit
a skip writes nothing.

The tutorial reload drops in-memory state. Flush pending inserts with
`navigator.sendBeacon` on `pagehide` and before `TutorialMode.launch()` and
`TutorialMode.exit()`. Read `browser_id`, `session_id`, and `player_id` back
from storage when the simulation starts. The tutorial loads no saved game
and has no auth session; that is fine, because these writes do not need one.

The endpoint has to be unauthenticated, same as `/api/auth/` and
`/api/timestamp`. `/api/` requires `PlayerAuthenticator`, and signup has no
player yet. Accept only `step_key` values present in `onboarding_step` for
the session's `content_version`. Rate-limit by IP and by `browser_id`.
Accept `player_id` only on the `reached` rows in the table in section 1:
`signup.employee_record` and `orientation.tutorial_offer` for `tutorial-4`,
and `tutorial.loading` for `tutorial-4-replay`. Reject it anywhere else.

Signup and orientation screens go through `MenuPageRouter.goto`, which is
the place to insert the signup keys. In the tutorial, `TutorialDirector.say`,
`ask`, and `cutscene` already wrap each step.

## 3. Catalog for `tutorial-4`

`step_order` follows this list. `previous_step_key` is the previous line.
Screens between the end of signup and the offer (Orientation 1–8) are not
keys. A player who leaves there has a `player_id` and no tutorial row.

`signup.recovery_key_faq` is `step_order` 0. Insert `reached` for it when the
FAQ is opened. It has no `previous_step_key`, and nothing points at it, so
it does not change drop-off. The main line is `step_order` 1–12, and
`signup.recovery_key_confirm` still points at `signup.recovery_key_create`.

### Signup

| step_order | step_key | Shown |
|---|---|---|
| 1 | `signup.connecting` | `ConnectingToCorp1` |
| 2 | `signup.connected` | `ConnectingToCorp2` |
| 3 | `signup.incoming_call` | `IncomingCall1` |
| 4 | `signup.hr_greeting` | `IncomingCall2` |
| 5 | `signup.orientation_brief` | `IncomingCall3` |
| 6 | `signup.profile` | `SetUsername` |
| 7 | `signup.profile_confirmed` | "Welcome, …" |
| 8 | `signup.recovery_key_intro` | `RecoveryKeyIntro` |
| 9 | `signup.recovery_key_create` | `RecoveryKeyCreation` |
| 10 | `signup.recovery_key_confirm` | `RecoveryKeyConfirmation` |
| 11 | `signup.submit` | `SignupSuccess` |
| 12 | `signup.employee_record` | player exists; insert carries `player_id` |

### Tutorial

The offer is the first tutorial step (`previous_step_key` null). The FTL
jump is the last: no row points at it.

| step_order | step_key |
|---|---|
| 1 | `orientation.tutorial_offer` |
| 2 | `tutorial.loading` |
| 3 | `tutorial.intro.welcome` |
| 4 | `tutorial.intro.alpha_base` |
| 5 | `tutorial.intro.alpha_ore` |
| 6 | `tutorial.intro.refinery` |
| 7 | `tutorial.intro.ore_reserves` |
| 8 | `tutorial.intro.ore_thefts` |
| 9 | `tutorial.intro.cmd_ship` |
| 10 | `tutorial.intro.cmd_ship_warning` |
| 11 | `tutorial.raid.raiders_attack` |
| 12 | `tutorial.raid.planetary_defenses` |
| 13 | `tutorial.raid.inspect_defenses` |
| 14 | `tutorial.raid.cmd_ship_protects` |
| 15 | `tutorial.raid.cmd_ship_strike` |
| 16 | `tutorial.raid.cmd_ship_destroyed` |
| 17 | `tutorial.raid.breach_countdown` |
| 18 | `tutorial.rebuild.select_command_tile` |
| 19 | `tutorial.rebuild.open_deploy` |
| 20 | `tutorial.rebuild.deploy_cmd_ship` |
| 21 | `tutorial.rebuild.battery` |
| 22 | `tutorial.defend.unprotected` |
| 23 | `tutorial.defend.select_tank` |
| 24 | `tutorial.defend.press_defend` |
| 25 | `tutorial.defend.choose_sam_launcher` |
| 26 | `tutorial.defend.icon_legend` |
| 27 | `tutorial.defend.cmd_ship_delay` |
| 28 | `tutorial.first_attack.goal` |
| 29 | `tutorial.first_attack.select_tank` |
| 30 | `tutorial.first_attack.choose_rail_gun` |
| 31 | `tutorial.first_attack.choose_target` |
| 32 | `tutorial.first_attack.combat` |
| 33 | `tutorial.first_attack.went_poorly` |
| 34 | `tutorial.first_attack.blocked` |
| 35 | `tutorial.first_attack.counter_attacks` |
| 36 | `tutorial.first_attack.defender_first` |
| 37 | `tutorial.first_attack.avoid_counters` |
| 38 | `tutorial.first_attack.battlegrounds` |
| 39 | `tutorial.first_attack.rail_gun_land_only` |
| 40 | `tutorial.bomber.select_bomber` |
| 41 | `tutorial.bomber.choose_weapon` |
| 42 | `tutorial.bomber.choose_target` |
| 43 | `tutorial.bomber.combat` |
| 44 | `tutorial.bomber.success` |
| 45 | `tutorial.bomber.close_to_victory` |
| 46 | `tutorial.free_play.destroy_cmd_ship` |
| 47 | `tutorial.new_cmd_ship.raiders_repelled` |
| 48 | `tutorial.new_cmd_ship.arriving` |
| 49 | `tutorial.new_cmd_ship.arrival` |
| 50 | `tutorial.new_cmd_ship.secure` |
| 51 | `tutorial.end.completed` |
| 52 | `tutorial.end.certified` |
| 53 | `tutorial.end.ftl_jump` |

### Replay: `tutorial-4-replay`

Combat Training re-run from the Account menu. There is no offer and no FTL
jump, and no signup phase. It is the tutorial list above without
`orientation.tutorial_offer` and `tutorial.end.ftl_jump`, with every
`step_order` one lower: 51 rows, `tutorial.loading` at 1 (`previous_step_key`
null) through `tutorial.end.certified` at 51 (nothing points at it). The keys
are the same as `tutorial-4`.

A key is not reused for a different step. Renaming a step, or changing what
the player has to do, means a new key and a new `content_version`.

## 4. Reading it

Filter with `onboarding_session.interface_name` and `guild_id`. Compare by
grouping on those columns. The queries below show one version and one phase;
add the filter or the extra `GROUP BY` column the same way on each.

Active and inactive are not stored. Join `player_id` to
`structs.player_address_activity` and compare `max(block_time)` with the
cutoff. That join sees linked sessions only: a finished signup, a tutorial
taken in a later visit, or a replay. Sessions that left during signup have no
`player_id`. Signup drop-off is filtered by interface and guild. It cannot be
split into active and inactive: the people who left during signup never
became players.

A signup session that goes on to the offer has two rows with the same
`player_id`, so an unfiltered join on `player_id` counts it twice. Pick one:

- "Finished signup": filter on `step_key = 'signup.employee_record'`.
- "Any linked session": count `DISTINCT session_id`.

Add `content_version` to the filter to keep replays apart from first runs.

The `tutorial-4` tutorial funnel includes sessions where the tutorial was
taken in a later visit (no `signup.*` rows). In those sessions the offer row
means the tutorial was taken, so the offer step shows no declines and the
first drop is after it. The offer is tracked per browser, so
some of these are existing players on a new browser. For new players only,
keep sessions that have a `signup.employee_record` row.

Individual drop-off at a step is sessions that reached it, did not reach the
step whose `previous_step_key` is this one, and have gone idle. Cumulative
drop-off is `1 - reached / reached at step 1` of that phase.

```sql
WITH idle AS (
    SELECT session_id
      FROM structs.onboarding_progress
     GROUP BY session_id
    HAVING max(recorded_at) < now() - INTERVAL '1 day'
)
SELECT d.step_order,
       d.step_key,
       count(DISTINCT r.session_id) AS reached,
       count(DISTINCT r.session_id) FILTER (
           WHERE nx.session_id IS NULL AND i.session_id IS NOT NULL
       ) AS dropped
  FROM structs.onboarding_step d
  JOIN structs.onboarding_progress r
    ON r.step_key = d.step_key AND r.kind = 'reached'
  JOIN structs.onboarding_session s
    ON s.session_id = r.session_id
   AND s.content_version = d.content_version
  LEFT JOIN structs.onboarding_step nxt
    ON nxt.content_version = d.content_version
   AND nxt.previous_step_key = d.step_key
  LEFT JOIN structs.onboarding_progress nx
    ON nx.session_id = r.session_id
   AND nx.step_key = nxt.step_key
   AND nx.kind = 'reached'
  LEFT JOIN idle i ON i.session_id = r.session_id
 WHERE d.content_version = 'tutorial-4'
   AND d.phase = 'signup'          -- or 'tutorial'
 GROUP BY d.step_order, d.step_key
 ORDER BY d.step_order;
```

On the last signup step the successor join is empty, so treat
`signup.employee_record` separately: reached with a null `player_id` and
idle means they never finished signup. Reached with a `player_id` means
signup completed. On `tutorial.end.ftl_jump`, a `reached` row means the
tutorial was finished.

Tutorial outcome, among sessions that reached the offer:

- **Completed.** A `reached` row for `tutorial.end.ftl_jump`.
- **Declined.** A `skipped` row for `orientation.tutorial_offer` and no
  `tutorial.end.ftl_jump` row. Only signup-tab sessions can have this; a
  skip in a later visit is not recorded.
- **Left during the tutorial.** Some tutorial `reached` row, no
  `tutorial.end.ftl_jump`, no `skipped` on the offer, and the session is idle.

Individual skip rate at a tutorial step is `skipped` rows divided by
`reached` rows for that key. Cumulative skip counts a session once, at its
earliest skipped step: sessions with a `skipped` row at `step_order <= N`,
divided by sessions that reached `orientation.tutorial_offer`. The offer's
own skip is the declined count above, not part of the in-tutorial skip rate.
Limit the in-tutorial rate to sessions that reached `tutorial.loading`.

The outcome and skip rules above are for `tutorial-4`. For
`tutorial-4-replay`, which has no offer or FTL jump:

- **Completed.** A `reached` row for `tutorial.end.certified`.
- **Left during the replay.** A `reached` row for `tutorial.loading`, no
  `tutorial.end.certified`, and the session is idle.
- **Cumulative skip.** Divide by sessions that reached `tutorial.loading`.

The drop-off query above works unchanged with
`d.content_version = 'tutorial-4-replay'` and `d.phase = 'tutorial'`.

## 5. Already in the database

No new table for these. They join to a finished signup through
`onboarding_progress.player_id`, filtered on
`step_key = 'signup.employee_record'` (see section 4).

| Question | Read |
|---|---|
| Ore mined | `structs.ledger`: `action = 'mined'`, `direction = 'credit'`, `denom = 'ore'`, summed on `amount_p` (grams), joined through `structs.player_address` |
| Alpha refined | `structs.ledger`: `action = 'refined'`, `direction = 'credit'`, `denom = 'ualpha'`, summed on `amount_p` (micrograms). `structs.api_inventory` is the current balance, not this total |
| Raids | `structs.planet_raid` for the current raid; `structs.planet_activity` where `category = 'raid_status'` for history |
| Planets | `structs.planet` |
| Guild | `structs.player.guild_id` |
| Play length of an idle player | `max(structs.player_address_activity.block_time) - structs.player.created_at`, for players whose `max(block_time)` is older than the cutoff. A player can have more than one address row; the index on `player_id` is not unique |

Interface on those player rows is the signup session's `interface_name`,
joined on `player_id` through the `signup.employee_record` row. Other linked
sessions (tutorials taken in later visits, replays) can have a different
interface. Players created before this telemetry have no signup session row,
though they can have later-visit or replay sessions.
