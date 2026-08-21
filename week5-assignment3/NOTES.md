# Week 5 · Assignment 3 — Indexing, transactions & query plans

Task Management domain, PostgreSQL. Every number in this file was measured, not
estimated. Where an index made no difference, that is what is written down.

**Files:** `perf.sql` (indexes, transaction, rollback, before/after plans),
`challenge/x1_composite_index.sql`, `challenge/x2_scale_test.sql`,
`challenge/x3_lost_update.sql`.

Required work:
  psql -d taskmgr -f perf.sql

Challenges — run in THIS order (X1 needs the rows X2 loads;
on the 15-row seed X1 shows only Seq Scans):
  psql -d taskmgr -f challenge/x2_scale_test.sql
  psql -d taskmgr -f challenge/x1_composite_index.sql
  psql -d taskmgr -f challenge/x3_lost_update.sql

X2 leaves ~20,015 rows in tasks. To restore:
  psql -d taskmgr -f ../week5-assignment1/seed.sql
  psql -d taskmgr -c "ANALYZE;"

Uses psql (the files contain \echo). PostgreSQL 18.

**Run order:** `perf.sql` → `challenge/x2_scale_test.sql` → `challenge/x1_composite_index.sql`
→ `challenge/x3_lost_update.sql`. X1 needs X2's 20,000 rows to show anything (see §5).

---

## 1. The headline finding

On the 15-row seed, **the indexes changed nothing.** Both before/after plan pairs in
§4 are byte-for-byte identical: same `Seq Scan`, same cost, same node. The planner was
right and the indexes were correctly ignored.

At 20,015 rows the same indexes produce a **2.2× faster** execution on a selective
query and eliminate a sort entirely on an `ORDER BY ... LIMIT`. Both measured in §6.

That contrast is the whole assignment. An index is not a free win — it is a bet that
seeking beats scanning, and on one 8 kB page that bet always loses.

---

## 2. W1 + W2 — the indexes, and the query each one serves

Five indexes. Each names the query that justifies it; an index with no named query
should not exist, because it costs disk and slows every write.

| Index | Column(s) | Serves | Reason |
| --- | --- | --- | --- |
| `idx_tasks_project_id` | `tasks(project_id)` | A2 Q1, Q7 | **W1, required.** PostgreSQL does **not** index a foreign key for you — an FK is a rule, not an access path. Also used by `ON DELETE CASCADE` from `projects`: without it, deleting a project sequentially scans `tasks` to find its children. |
| `idx_tasks_status` | `tasks(status)` | A2 Q2, Q5, Q6 | Q2 groups by it, Q5 and Q6 filter on it. **Caveat:** only 3 distinct values, so it is low-cardinality — `status = 'done'` matches a third of the table and the planner often prefers a scan. Measured cost 383.44 vs 470.19 for a seq scan at 20k rows: a win, but a narrow one. This is the weakest of the five. |
| `idx_tasks_assignee_id` | `tasks(assignee_id)` | A2 Q3, Q5, Q6 | The other unindexed FK. Six distinct values plus NULL, so far more selective than `status` — and it is the index that produces the 2.2× win in §6. Also serves `ON DELETE SET NULL` when a user is removed. |
| `idx_tasks_due_date` | `tasks(due_date)` | A2 Q1, Q5 | Q1 sorts on it, Q5 range-filters on it. A b-tree serves both: it returns rows already ordered, which lets the planner drop the `Sort` node entirely — measured in §6.4, the single most dramatic result in this study. |
| `idx_task_tags_tag_id` | `task_tags(tag_id)` | A2 Q4 | The composite PK `(task_id, tag_id)` already indexes `task_id` as its leftmost column, so "tags for a task" is covered. The reverse — "tasks carrying this tag" — is **not**, because `tag_id` is the second column and cannot be used alone. That is the leftmost-prefix rule, proved in §5. |

**What I deliberately did not index.** `tasks.priority` (5 values, never filtered
alone), `users.name`, `comments.author_id` (no query in Assignment 2 reads comments by
author), and anything on `projects` or `tags` — both are tiny lookup tables where a
scan will always win. Adding those would have hit five indexes' worth of write cost
for no read benefit.

**The cost side.** At 20,015 rows (§6.5):

```
tasks                 1760 kB
tasks_pkey             456 kB
idx_tasks_assignee_id  184 kB
idx_tasks_due_date     168 kB
idx_tasks_status       160 kB
idx_tasks_project_id   144 kB
```

The four added indexes total **656 kB against a 1,760 kB table — 37% overhead**, and
every `INSERT` into `tasks` now maintains five b-trees instead of one. That is the
price of the read speedups below, and it is why "index everything" is not a strategy.

---

## 3. C1 — the multi-statement transaction

**Scenario.** User 4 (Daniyal) is leaving project 1. Two writes must both happen or
neither: reassign his tasks in that project to user 2, then delete his membership row.

```sql
BEGIN;
UPDATE tasks SET assignee_id = 2 WHERE assignee_id = 4 AND project_id = 1;
DELETE FROM project_members WHERE user_id = 4 AND project_id = 1;
COMMIT;
```

**Measured result:**

| | user 4's tasks in p1 | user 2's tasks in p1 | membership rows |
| --- | --- | --- | --- |
| before | 1 | 2 | 1 |
| after `COMMIT` | **0** | **3** | **0** |

The task moved *and* the membership is gone — one atomic unit.

**Why a transaction and not two statements.** Each half alone is a broken state, not a
smaller version of the right one. If the `UPDATE` committed and the `DELETE` failed,
Daniyal keeps access to a project he no longer works on — a security problem. If the
`DELETE` committed and the `UPDATE` failed, tasks point at a user with no membership —
Phase 4's role-based access checks would then have to decide what to do with a task
assigned to a non-member. Neither is a state the application should ever observe, and
`BEGIN ... COMMIT` is what makes it unobservable.

---

## 4. C2 — `ROLLBACK` leaves the data exactly as it was

Counts before, real damage inside the transaction, then `ROLLBACK`:

| | tasks | project_members | comments | task_tags |
| --- | --- | --- | --- | --- |
| before | 15 | 10 | 10 | 23 |
| mid-transaction | 9 | 6 | 8 | 16 |
| after `ROLLBACK` | **15** | **10** | **10** | **23** |

The transaction deleted project 2 (cascading to its 6 tasks, and those tasks to their
`task_tags` and `comments`) and reassigned every remaining task. Mid-transaction the
damage is real and visible to that session. After `ROLLBACK` all four counts are
identical to the start.

`perf.sql` asserts this in a `DO` block rather than leaving it to the reader:

```
PASS: ROLLBACK restored the seed exactly (15 tasks, 10 memberships, 10 comments, 23 task_tags)
```

Worth noting the mid-transaction row is what the *other* sessions never saw. Under
`READ COMMITTED` a concurrent connection reading `tasks` during that window still saw
15 rows — isolation and atomicity are the same mechanism seen from two angles.

---

## 5. C3 — `EXPLAIN ANALYZE`, before and after

Two queries from Assignment 2, on the **15-row seed**.

### 5.1 Query A — tasks in one project, by due date (A2 Q1)

```sql
SELECT id, title, status, due_date FROM tasks
WHERE project_id = 1 ORDER BY due_date ASC NULLS LAST;
```

**BEFORE** (no indexes beyond PK/UNIQUE):

```
Sort  (cost=1.33..1.35 rows=9 width=35) (actual time=0.053..0.054 rows=9 loops=1)
  Sort Key: due_date
  Sort Method: quicksort  Memory: 25kB
  ->  Seq Scan on tasks  (cost=0.00..1.19 rows=9 width=35) (actual time=0.014..0.017 rows=9 loops=1)
        Filter: (project_id = 1)
        Rows Removed by Filter: 6
        Buffers: shared hit=1
Execution Time: 0.090 ms
```

**AFTER** `idx_tasks_project_id` + `idx_tasks_due_date`:

```
Sort  (cost=1.33..1.35 rows=9 width=35) (actual time=0.044..0.045 rows=9 loops=1)
  Sort Key: due_date
  Sort Method: quicksort  Memory: 25kB
  ->  Seq Scan on tasks  (cost=0.00..1.19 rows=9 width=35) (actual time=0.013..0.015 rows=9 loops=1)
        Filter: (project_id = 1)
        Rows Removed by Filter: 6
        Buffers: shared hit=1
Execution Time: 0.074 ms
```

**Reading.** *No node changed.* Still `Seq Scan`, still `Sort`, cost identical at
`1.19` / `1.33`. Execution time went 0.090 → 0.074 ms, which is **noise, not a
speedup** — repeated runs move it either way by more than that gap. I am not claiming
an improvement.

**Why.** All 15 rows live in a single 8 kB page: `Buffers: shared hit=1`. A seq scan
reads that one page. An index scan would read the index root, a leaf, *and then* the
same table page — strictly more work. The filter discards only 6 rows, so there is
nothing to save.

**Is the index broken, or is the planner choosing?** Forcing it (`SET enable_seqscan =
off`) gives:

```
Index Scan using idx_tasks_project_id on tasks  (cost=0.14..12.29 rows=9 width=25)
```

against the seq scan's `cost=0.00..1.19`. The index **is** usable — the planner just
priced it at roughly **10× the cost** and declined. That is the difference between "my
index doesn't work" and "my index isn't worth it yet", and only forcing it tells you
which one you have.

### 5.2 Query B — overdue tasks with the assignee's name (A2 Q5)

```sql
SELECT t.id, t.title, t.due_date, u.name FROM tasks t
LEFT JOIN users u ON u.id = t.assignee_id
WHERE t.due_date < CURRENT_DATE AND t.status <> 'done' ORDER BY t.due_date;
```

**BEFORE:**

```
Sort  (cost=2.48..2.49 rows=5 width=41) (actual time=0.062..0.064 rows=3 loops=1)
  ->  Hash Left Join  (cost=1.14..2.42 rows=5 width=41) (actual time=0.034..0.037 rows=3 loops=1)
        Hash Cond: (t.assignee_id = u.id)
        ->  Seq Scan on tasks t  (cost=0.00..1.26 rows=5 width=33)
              Filter: ((status <> 'done'::text) AND (due_date < CURRENT_DATE))
              Rows Removed by Filter: 12
        ->  Hash  (cost=1.06..1.06 rows=6 width=16)
              ->  Seq Scan on users u  (cost=0.00..1.06 rows=6 width=16)
Execution Time: 0.107 ms
```

**AFTER** `idx_tasks_status` + `idx_tasks_due_date` + `idx_tasks_assignee_id`:

```
Sort  (cost=2.48..2.49 rows=5 width=41) (actual time=0.065..0.067 rows=3 loops=1)
  ->  Hash Left Join  (cost=1.14..2.42 rows=5 width=41) (actual time=0.035..0.038 rows=3 loops=1)
        Hash Cond: (t.assignee_id = u.id)
        ->  Seq Scan on tasks t  (cost=0.00..1.26 rows=5 width=33)
              Filter: ((status <> 'done'::text) AND (due_date < CURRENT_DATE))
              Rows Removed by Filter: 12
        ->  Hash  (cost=1.06..1.06 rows=6 width=16)
              ->  Seq Scan on users u  (cost=0.00..1.06 rows=6 width=16)
Execution Time: 0.107 ms
```

**Reading.** Identical, down to the execution time. Both scans stayed sequential and
the `Hash Left Join` was untouched.

Two extra reasons beyond table size. First, `status <> 'done'` is an **inequality** —
a b-tree can seek to a range, not to "everything except one value", so
`idx_tasks_status` was never a candidate for that predicate. Second, `users` has 6
rows; hashing all of them costs `1.06`, so an index lookup per row could not compete
even with a large `tasks` table.

**Honest summary of C3: two before/after pairs, two "no change" results.** The
mechanism is understood, the alternative was forced and measured to be worse, and §6
shows the size at which the answer flips.

---

## 6. Challenge X2 — the fair test at 20,000 rows

`generate_series` loads 20,000 rows with realistic spread (status cycling over 3
values, `assignee_id` over 6 plus NULL every 7th row, `due_date` across a 120-day
window). Total 20,015.

### 6.1 The `ANALYZE` lesson — the most valuable result in this file

Immediately after the bulk load, **before** `ANALYZE`:

```
Index Scan using idx_tasks_project_id on tasks
  (cost=0.28..214.93 rows=1980 width=25) (actual time=0.013..1.556 rows=10009 loops=1)
```

Estimated **1,980** rows. Actual **10,009**. Off by 5×.

After `ANALYZE tasks`:

```
Bitmap Heap Scan on tasks  (cost=117.86..462.97 rows=10009 width=19)
                           (actual time=0.208..1.685 rows=10009 loops=1)
  ->  Bitmap Index Scan on idx_tasks_project_id  (cost=0.00..115.35 rows=10009 width=0)
```

Estimate **10,009** vs actual **10,009** — exact. And the plan *changed shape*, from
`Index Scan` to `Bitmap Heap Scan`, because with correct statistics the planner
realised it was fetching half the table and switched to the strategy that batches heap
access instead of jumping row by row.

**The planner does not count rows — it reads statistics.** Stale statistics produce
confidently wrong plans, and no amount of correct indexing fixes that. This is why
`ANALYZE` belongs in any bulk-load or migration script.

### 6.2 Where the index actually wins — a selective predicate

```sql
SELECT id, title, due_date FROM tasks WHERE assignee_id = 4 AND status <> 'done';
```

**With the index:**

```
Bitmap Heap Scan on tasks  (cost=38.21..301.09 rows=1906 width=23)
                           (actual time=0.090..0.888 rows=2859 loops=1)
  Recheck Cond: (assignee_id = 4)
  Filter: (status <> 'done'::text)
  Heap Blocks: exact=220
  ->  Bitmap Index Scan on idx_tasks_assignee_id  (cost=0.00..37.73 rows=2859 width=0)
        (actual time=0.066..0.066 rows=2860 loops=1)
Execution Time: 1.027 ms
```

**Index access disabled (the no-index baseline):**

```
Seq Scan on tasks  (cost=0.00..520.22 rows=1906 width=23)
                   (actual time=0.009..2.130 rows=2859 loops=1)
  Filter: ((status <> 'done'::text) AND (assignee_id = 4))
  Rows Removed by Filter: 17156
Execution Time: 2.224 ms
```

| | cost | execution | rows discarded |
| --- | --- | --- | --- |
| Bitmap Index Scan | **301.09** | **1.027 ms** | 0 (index found them) |
| Seq Scan | 520.22 | 2.224 ms | **17,156** |

**Reading.** The node changed from `Seq Scan` to `Bitmap Heap Scan` feeding off a
`Bitmap Index Scan`. Cost fell 42%, actual time **2.2× faster**. The decisive line is
`Rows Removed by Filter: 17156` — the seq scan reads and throws away 17,156 rows the
index never touches. That ratio is what selectivity means, and it is why
`assignee_id` (6 values) earns its index while `status` (3 values) barely does.

### 6.3 Why `project_id` *still* doesn't benefit, even at 20k rows

`project_id = 1` matches 10,009 of 20,015 rows — half the table. The planner uses the
index (§6.1) but a bitmap scan touching half the pages is barely better than reading
them all. **Table size alone does not justify an index; selectivity does.** A
non-selective predicate stays non-selective at any scale.

### 6.4 The clearest win — an index that eliminates the sort

```sql
SELECT id, title, due_date FROM tasks ORDER BY due_date ASC NULLS LAST LIMIT 20;
```

```
Limit  (cost=0.29..1.55 rows=20 width=23) (actual time=0.009..0.019 rows=20 loops=1)
  ->  Index Scan using idx_tasks_due_date on tasks
        (cost=0.29..1264.44 rows=20015 width=23) (actual time=0.008..0.017 rows=20 loops=1)
Execution Time: 0.026 ms
```

**No `Sort` node at all.** A b-tree is already ordered, so the index scan hands rows
to `LIMIT` in the right sequence and stops after 20. Without the index this needs a
full scan of 20,015 rows plus a quicksort of all of them, then discards all but 20.

Note the cost range `0.29..1264.44`: the planner's *total* cost if it read everything
is 1264, but the *startup* cost is 0.29, and `LIMIT 20` only pays a fraction. Reading
both halves of a cost range is how you spot this pattern. **0.026 ms** — the fastest
result in this study, and the one I would cite first if asked to justify an index.

### 6.5 What it all costs

See §2. Four added indexes = 656 kB on a 1,760 kB table, plus write amplification on
every `INSERT`/`UPDATE`/`DELETE`.

---

## 7. Challenge X1 — composite index and the leftmost-prefix rule

Index on `tasks(project_id, status)`, with the single-column indexes on those columns
**dropped** so only the index under test can be used. All numbers at 20,015 rows —
on the 15-row seed every variant is a `Seq Scan` and the experiment shows nothing.

| Query | Plan | Cost |
| --- | --- | --- |
| `WHERE project_id = 1 AND status = 'done'` | **Bitmap Index Scan** on the composite | **49.66** |
| `WHERE project_id = 1` (leftmost alone) | Seq Scan | 470.19 |
| `WHERE status = 'done'` (second alone) | Seq Scan | 470.19 |

A b-tree on `(a, b)` is sorted by `a`, then by `b` within each `a`. So `a = ?` is a
contiguous range and `a = ? AND b = ?` is a narrower range inside it — but `b = ?`
alone is scattered throughout, with no range to seek to. Like a phone book ordered by
(surname, forename): finding every "Khan" is easy, finding every "Ayesha" means
reading the whole book.

### The sharpest evidence — same columns, order reversed

Both of these return the same 6,674 rows for `status = 'done'`:

| Index | status position | Cost |
| --- | --- | --- |
| `(status, project_id)` | leftmost | **78.34** |
| `(project_id, status)` | second | **230.40** |

**~3× the cost for the same query, from column order alone.** The second index isn't
unusable — forced, it degrades from a range seek to reading every entry and filtering.

### The nuance the brief's Check doesn't mention

The rule says `WHERE project_id = ?` *can* use `(project_id, status)`, and it can —
but the planner chose a `Seq Scan` anyway, because that predicate matches half the
table. So **"usable" and "used" are different questions:**

- **usable** — decided by index structure (the prefix rule)
- **used** — decided by the planner's cost estimate (selectivity)

A correctly designed composite index can still go unused. That is not a bug; it is the
planner being right.

**Design rule:** put the equality-filtered column with the most distinct values first.
On this data `status` has 3 and `project_id` has 2 — neither is selective, which is
exactly why the single-column indexes in §2 earn their place and this composite one is
a demonstration rather than a recommendation.

---

## 8. Challenge X3 — the lost update, and `FOR UPDATE`

Reproduced with two genuinely concurrent connections, not a narrated walkthrough.

**Measured:** broken version `3 → 4`. Fixed version `3 → 5`.

### The interleaving that loses an update

Starting `priority = 3`:

| step | Session A | Session B |
| --- | --- | --- |
| 1 | `BEGIN;` | |
| 2 | `SELECT priority ...` → **3** | |
| 3 | | `BEGIN;` |
| 4 | | `SELECT priority ...` → **3** |
| 5 | `UPDATE ... SET priority = 3 + 1` → writes 4 | |
| 6 | `COMMIT;` | |
| 7 | | `UPDATE ... SET priority = 3 + 1` → writes **4 again** |
| 8 | | `COMMIT;` |

Final value: **4**. Two increments applied, one silently lost.

**Why.** Both sessions read 3 at steps 2 and 4. Neither read took a lock — a plain
`SELECT` under `READ COMMITTED` takes no row lock, because readers never block
readers. Both computed `3 + 1 = 4` in their own memory. A wrote 4; B overwrote it with
the same 4.

**The database did nothing wrong.** No constraint was violated, no error raised, both
`COMMIT`s succeeded. The bug is the *shape of the logic*: the new value was decided
outside the database from a number that went stale before the write landed.

Note step 7 doesn't even block — A had already committed, releasing its lock. Had B's
`UPDATE` arrived while A was open, B would have waited, then under `READ COMMITTED`
re-read the row and *still* written its stale 4.

### The fix

```sql
BEGIN;
SELECT priority FROM tasks WHERE id = 1 FOR UPDATE;   -- locks the row
UPDATE tasks SET priority = (SELECT priority FROM tasks WHERE id = 1) + 1 WHERE id = 1;
COMMIT;
```

`FOR UPDATE` takes the exclusive row lock at **read** time, so B's `SELECT` blocks
until A commits. The critical part: when B unblocks, `READ COMMITTED` re-reads and B's
`SELECT` returns **4** — A's committed value, not the stale 3. So B computes 4 + 1 = 5.
The lock didn't just prevent a conflict; it made B's read correct.

Final value: **5**. Both increments counted.

### Three other fixes, and when each is right

1. **Do the arithmetic in the database** — `UPDATE tasks SET priority = priority + 1`.
   No separate read, nothing can go stale, no explicit lock needed (a single `UPDATE`
   is atomic). **The best fix whenever the new value is a function of the old one** —
   which is true here, making it the one I would ship.
2. **`SERIALIZABLE` isolation** — the second transaction fails at `COMMIT` with
   SQLSTATE `40001` instead of losing the update. Correct, but the application must
   catch and retry.
3. **Optimistic locking** — a `version` column, `WHERE id = ? AND version = ?`, then
   check the affected row count. Holds no lock across think time, so it suits a user
   editing a form for minutes. This is what TypeORM's `@VersionColumn` implements —
   worth knowing before Week 6.

**When `FOR UPDATE` is right:** the new value depends on more than the old one (other
rows, business rules, an external call), so option 1 is unavailable, and the
transaction is short enough that holding a lock is cheap.

**Its cost:** it serialises access to that row; everyone else waits. Lock late, hold
briefly, and always lock rows in a consistent order across the codebase — two
transactions locking the same two rows in opposite orders is a deadlock. PostgreSQL
detects it and kills one with SQLSTATE `40P01`, survivable only if the app retries.

---

## 9. Acceptance criteria

- [x] **`perf.sql` creates at least 3 indexes** — 5 created, §2 names the query each serves and flags `idx_tasks_status` as the weakest
- [x] **`NOTES.md` justifies each one** — §2, with the 656 kB / 37% disk cost stated as the other side of the ledger
- [x] **The transaction commits correctly** — §3, 1 task reassigned and the membership row removed atomically
- [x] **The rollback demo leaves row counts unchanged** — §4, before/after `SELECT count(*)` both 15 / 10 / 10 / 23, machine-asserted
- [x] **`NOTES.md` shows two `EXPLAIN ANALYZE` before/after pairs with a correct reading of the plan change** — §5. Both pairs show **no change**, with the mechanism explained, the forced alternative measured at 7× the cost, and §6 showing where the answer flips
- [x] Challenges X1 (§7), X2 (§6), X3 (§8)
- [x] Delivered via an open PR

---

## 10. Notes for the reviewer

1. **Both C3 pairs show no plan change.** That is the honest result on 15 rows, and the
   brief predicts it ("on a fifteen-row table the planner will ignore your beautiful
   index... that surprise is the lesson"). Rather than stopping there, §5 forces the
   index to prove it is usable-but-costlier, and §6 re-runs the comparison at 20k rows
   where it wins 2.2×.
2. **X1 must run after X2.** On the 15-row seed all three composite-index queries come
   back `Seq Scan` and the file appears to disprove the leftmost-prefix rule. Flagged
   in the file header too.
2b. **`ANALYZE` before any `EXPLAIN`.** Every plan quoted here was captured with
   current statistics. Skipping it gives cost estimates based on a default assumption
   of ~3 rows, and the numbers become meaningless — I hit exactly that while
   collecting §5.1 and had to re-measure.
3. **X2 leaves ~20,015 rows in `tasks`.** Restore with `psql -f seed.sql` then
   `ANALYZE;` — and the `ANALYZE` matters, or the planner keeps reasoning about rows
   that no longer exist, which is §6.1's mistake in reverse.
4. **§6.2 disables index access rather than dropping the index** to simulate the
   baseline. Cleaner than `DROP`/`CREATE`: identical cache state, no DDL timing noise.
   The trade-off is that it measures the planner's alternative rather than a genuinely
   index-free database — worth stating, since the two are not quite the same thing.
5. **Timing noise.** Sub-millisecond differences on the 15-row table (0.090 vs
   0.074 ms) are not evidence of anything and I have not treated them as such. The
   claims rest on **plan shape** and **cost**, with actual time cited only where the
   gap is large enough to survive repetition (§6.2, §6.4).
