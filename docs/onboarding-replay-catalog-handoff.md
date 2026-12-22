# Reply: replay catalog and player links

Audience: structs-webapp team. Reply to "Onboarding telemetry: replay catalog
and player links" (Nov 4, 2026).

Step 2 of the rollout is committed in structs-pg as
`table-onboarding-20261104-replay-catalog`. The design is as you proposed,
with a few changes to the `player_id` rules, listed below. The handoff also
reflects your later change: a later-visit session starts when the tutorial
is taken, and a skip in a later visit is not recorded.

## 1. What changed in structs-pg

`table-onboarding-20261104-replay-catalog`, requiring
`table-onboarding-20261019`:

- **Deploy.** Your `INSERT … SELECT` as written, which loads 51 rows of
  `tutorial-4-replay`. It also rewrites the `onboarding_session` and
  `onboarding_progress` table comments for the new `player_id` rule and for
  sessions that do not start at signup. The `onboarding_session` comment
  says a later session starts "at the tutorial offer". Since your change it
  starts when the tutorial is taken. That is slightly out of date but not
  misleading, so it stays until the next onboarding change rather than
  getting a sqitch change of its own.
- **Revert.** Deletes the `tutorial-4-replay` rows and restores the old
  comments. Progress rows do not reference the catalog, so a revert does not
  fail if replay rows already exist. Those sessions stop validating until it
  is redeployed.
- **Verify.** Checks that there are 51 rows, all in the tutorial phase,
  with `step_order` 1 to 51. Neither the offer nor the FTL jump is present.
  There is one head (`tutorial.loading`), and the list walks 51 steps to
  `tutorial.end.certified` with nothing after it. No step has two
  successors, and every `step_order` is the `tutorial-4` value minus 1.

There are no table, column, index, or grant changes. `structs_webapp`
already has `SELECT` on all of `onboarding_step`, so the new version is
readable with no new grant.

`docs/onboarding-telemetry-handoff.md` is updated:

- **Section 1.** Sessions can now start at signup, when the tutorial is
  taken from the offer in a later visit, or at `tutorial.loading` for a
  replay (on Start Tutorial). Opening or skipping the offer in a later
  visit, and cancelling a replay, write nothing. The one-insert rule is
  replaced by a table of which rows carry `player_id`, plus a note that the
  link is client-claimed.
- **Writes.** Skip Tutorial on the offer is recorded only in the signup tab.
- **Writes.** The session insert takes `:content_version`. The `player_id`
  insert now covers every allowed step, and the rejection rule lists the
  allowed rows.
- **Section 3.** Adds the `tutorial-4-replay` catalog.
- **Section 4.**
  - The `player_id` join sees every linked session, not only finished
    signups.
  - Explains the double-count and how to filter it.
  - Notes that later-visit sessions appear in the first-run funnel, and
    that their offer row means the tutorial was taken.
  - Declined applies to signup-tab sessions only.
  - Adds outcome rules for replays.
- **Section 5.** The player join filters on `signup.employee_record`, and
  interface comes from the signup session.

## 2. Changes to your proposal

**Replays add a third row that carries `player_id`.** Your "Player links"
section widens the rule to `orientation.tutorial_offer`. The replay section
also puts `player_id` on `tutorial.loading`. The rule in the handoff now
allows exactly these `reached` rows:

| `content_version` | Step | When |
|---|---|---|
| `tutorial-4` | `signup.employee_record` | Signup finished |
| `tutorial-4` | `orientation.tutorial_offer` | Offer opened in the signup tab, or tutorial taken in a later visit |
| `tutorial-4-replay` | `tutorial.loading` | Every replay |

For the webapp:

- **Step 1.** If the server-side validation that rejects `player_id` was
  widened only to the offer, step 3 will need `tutorial.loading` added for
  `tutorial-4-replay`. Otherwise the replay link row is rejected. Scoping it
  by version keeps a stray `player_id` on a first run's `tutorial.loading`
  out.
- **Step 3.** Send the replay's `player_id` on the `tutorial.loading`
  insert, not as a separate row. The primary key is
  `(session_id, step_key, kind)`, so a second `reached` insert for the same
  step does nothing.

**Section 4 needed more than the join note.** The outcome definitions, the
cumulative skip rate, and the rule that the FTL jump means "finished" all
depend on the offer or the FTL jump. Replays have neither. The handoff now
gives the replay rules:

- completed means a `reached` row for `tutorial.end.certified`;
- left means `tutorial.loading` reached, not certified, and the session is
  idle;
- the skip rate divides by sessions that reached `tutorial.loading`.

**Section 5 also assumed one session per player.** Interface came from
"the signup session, joined on `player_id`". With later-visit and replay sessions,
that join now needs `step_key = 'signup.employee_record'`. Any report built
on section 5 should add that filter.

## 3. Reports to check

Any query that joins `onboarding_progress.player_id` to player tables needs
one of these:

- **Finished signup:** `WHERE step_key = 'signup.employee_record'`.
- **Any linked session:** `count(DISTINCT session_id)`, plus a
  `content_version` filter if replays should stay out.

Filtering on `signup.employee_record` gives the same answer before and after
the webapp release.

Tutorial funnels on `tutorial-4` now include sessions where the tutorial was
taken in a later visit. For new players only, keep sessions with a
`signup.employee_record` row, or use `player_type=new` on the funnel
endpoint.

## 4. Rollout

| Step | Repo | Status |
|---|---|---|
| 1. Player links on the offer | structs-webapp | Written and tested; ships with step 3 |
| 2. Replay catalog, comments, doc | structs-pg | Committed; deploys with each guild's next sqitch run |
| 3. Replays as `tutorial-4-replay`, later sessions start when the tutorial is taken | structs-webapp | Written and tested; ships with step 1 |

A guild's replays are dropped until its database has the catalog. Before
releasing steps 1 and 3 to a guild, check:

```sql
SELECT count(*) FROM structs.onboarding_step
 WHERE content_version = 'tutorial-4-replay';   -- expect 51
```

A version with no catalog rows is dropped silently, so a missed deploy
would show up as missing data, not as errors.

## 5. Abandon and restart

Keep them out of this change. Abandoning is already worked out from idle
time and needs no key. Restarting is better recorded as a new session, the
same way replays are, than as a step key. If you want an explicit marker
instead, it most likely needs a new `kind`. That means changing the check
constraint on `onboarding_progress.kind`, which is a schema change, not
catalog data. Send a short proposal and we'll do it as its own change.

## 6. Deploys

The verify script runs on every sqitch deploy. On any guild database where
the catalog is not exactly as described above, the deploy fails, so a guild
cannot end up with a partial replay catalog.

Run numbering (first and repeat runs) and the new read endpoints need
nothing from structs-pg. They read the existing tables.
