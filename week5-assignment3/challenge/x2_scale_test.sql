-- =====================================================================
--  Week 5, Assignment 3 - CHALLENGE X2  (optional, extra marks)
--
--  "Insert thousands of rows with generate_series, run ANALYZE, then
--   repeat one of your EXPLAIN ANALYZE comparisons."
--
--  WHY THIS EXISTS: at 15 rows an index looks useless. At 20,000 rows it
--  looks obvious. perf.sql's section 3 honestly reports "no change" -
--  this file is the fair test that gives the index enough data to win,
--  and it is the difference between "my index did nothing" and "my index
--  does nothing at this size, and here is the size where it starts to
--  matter".
--
--  Run:  psql -v ON_ERROR_STOP=1 -d taskmgr -f challenge/x2_scale_test.sql
--
--  WARNING: this adds 20,000 rows to tasks. Re-run Assignment 1's
--  seed.sql afterwards to get back to the graded 15-row state. The last
--  section of this file tells you how.
-- =====================================================================

\pset pager off

\echo '== X2.0 Row count before the bulk load =='
SELECT count(*) AS tasks_before FROM tasks;

-- ---------------------------------------------------------------------
--  Bulk load. Values are derived from the series counter so the data has
--  realistic spread rather than 20,000 identical rows - an index on a
--  column where every value is the same is useless, and would make this
--  test lie in the opposite direction.
--
--      status       cycles through the three legal values
--      priority     cycles 1..5
--      project_id   alternates between the two real projects
--      assignee_id  cycles over the 6 users, NULL every 7th row
--      due_date     spreads over a 120-day window around today
-- ---------------------------------------------------------------------
\echo ''
\echo '== X2.1 Inserting 20,000 rows with generate_series =='
INSERT INTO tasks (title, status, priority, project_id, assignee_id, due_date)
SELECT 'Bulk task ' || g,
       (ARRAY['todo','in_progress','done'])[1 + (g % 3)],
       1 + (g % 5),
       1 + (g % 2),
       CASE WHEN g % 7 = 0 THEN NULL ELSE 1 + (g % 6) END,
       CURRENT_DATE + (g % 120) - 60
FROM   generate_series(1, 20000) AS g;

SELECT count(*) AS tasks_after FROM tasks;

-- =====================================================================
--  X2.2 THE ANALYZE LESSON - do this BEFORE running ANALYZE.
--
--  The planner does not count rows; it reads statistics collected by
--  ANALYZE. Right now those statistics still describe a 15-row table, so
--  the planner's estimates are wildly wrong and its plan choice is based
--  on fiction. Look at the gap between "rows=" (estimated) and
--  "actual ... rows=" in the output below.
-- =====================================================================
\echo ''
\echo '== X2.2 BEFORE ANALYZE - stale statistics, bad estimates =='
EXPLAIN (ANALYZE)
SELECT id, title FROM tasks WHERE project_id = 1;

\echo ''
\echo '== X2.3 Running ANALYZE to refresh the statistics =='
ANALYZE tasks;

\echo ''
\echo '== X2.4 AFTER ANALYZE - the estimate now matches reality =='
EXPLAIN (ANALYZE)
SELECT id, title FROM tasks WHERE project_id = 1;

-- =====================================================================
--  X2.5 The same comparison perf.sql ran at 15 rows, now at 20,015.
--
--  project_id = 1 matches about half the table, so it is NOT selective
--  and a scan is still reasonable. To show the index actually winning we
--  need a selective predicate - one assignee out of six, roughly 1/6th
--  of the rows.
--
--  enable_indexscan/bitmapscan off simulates the no-index baseline on
--  the same data, which is a cleaner comparison than dropping and
--  recreating the index (no cache differences, no timing noise from the
--  DDL itself).
-- =====================================================================
\echo ''
\echo '== X2.5a WITH the index available - selective query =='
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, due_date
FROM   tasks
WHERE  assignee_id = 4
  AND  status <> 'done';

\echo ''
\echo '== X2.5b Same query, index access disabled (the no-index baseline) =='
SET enable_indexscan  = off;
SET enable_bitmapscan = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, due_date
FROM   tasks
WHERE  assignee_id = 4
  AND  status <> 'done';
RESET enable_indexscan;
RESET enable_bitmapscan;

\echo ''
\echo '== X2.6 And the ORDER BY case - can the index skip the Sort? =='
\echo '-- A b-tree returns rows in order, so an index scan on due_date can'
\echo '-- feed an ORDER BY without a separate Sort node. Watch for the Sort'
\echo '-- disappearing when a LIMIT makes early termination worthwhile.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, due_date
FROM   tasks
ORDER  BY due_date ASC NULLS LAST
LIMIT  20;

-- =====================================================================
--  X2.7 Table and index sizes - the cost side of the ledger.
--  An index is not free: it occupies disk and every INSERT, UPDATE and
--  DELETE has to maintain it. This is the number that justifies asking
--  "which query needs this?" before creating one.
-- =====================================================================
\echo ''
\echo '== X2.7 What the indexes cost in disk =='
SELECT c.relname                                   AS object,
       pg_size_pretty(pg_relation_size(c.oid))      AS size
FROM   pg_class c
JOIN   pg_namespace n ON n.oid = c.relnamespace
WHERE  n.nspname = 'public'
  AND  (c.relname = 'tasks' OR c.relname LIKE 'idx_tasks%'
        OR c.relname = 'tasks_pkey')
ORDER  BY pg_relation_size(c.oid) DESC;

-- ---------------------------------------------------------------------
--  RESET. Get back to the graded 15-row seed:
--
--      psql -v ON_ERROR_STOP=1 -d taskmgr -f seed.sql
--
--  or, from the Assignment 1 folder, simply:  run.cmd
--
--  Either way, follow it with ANALYZE so the planner's statistics match
--  the small table again - otherwise the next EXPLAIN you run will be
--  reasoning about 20,000 rows that no longer exist. That is the same
--  mistake X2.2 demonstrated, in reverse.
-- ---------------------------------------------------------------------
\echo ''
\echo '=============================================================='
\echo ' X2 complete. tasks now holds ~20,015 rows.'
\echo ' To restore the graded state:  psql -d taskmgr -f seed.sql'
\echo ' then:                         ANALYZE;'
\echo '=============================================================='
