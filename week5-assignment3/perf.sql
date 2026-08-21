-- =====================================================================
--  CMIT Internship Program - Week 5, Assignment 3
--  File: perf.sql   -   Indexing, transactions and query plans
--  Domain: Task Management platform (schema.sql + seed.sql, Assignment 1)
--
--  Covers:  W1 index on tasks.project_id, justified in NOTES.md
--           W2 four more indexes, each with its own written reason
--           C1 a realistic multi-statement transaction (BEGIN..COMMIT)
--           C2 a ROLLBACK that provably changes nothing
--           C3 EXPLAIN ANALYZE on two queries, before and after an index
--
--  Challenges live in separate files so this one stays readable:
--           challenge/x1_composite_index.sql   leftmost-prefix rule
--           challenge/x2_scale_test.sql        20,000 rows + ANALYZE
--           challenge/x3_lost_update.sql       concurrency, FOR UPDATE
--
--  Run with:  psql -v ON_ERROR_STOP=1 -d taskmgr -f perf.sql
--
--  MEASURE, DO NOT GUESS. Section 1 captures the plans BEFORE any index
--  exists, section 2 creates the indexes, section 3 captures the same
--  plans AFTER. On a 15-row table the planner will mostly ignore the
--  indexes - that is the real result and NOTES.md says so plainly rather
--  than claiming an improvement that did not happen.
-- =====================================================================

\pset pager off
\timing off

-- =====================================================================
--  SECTION 0. Baseline - what indexes exist before we start?
--  Only the ones PostgreSQL created for PRIMARY KEY and UNIQUE. Every
--  foreign key in this schema is UNindexed, because Postgres does not
--  index a foreign key for you: an FK is a rule, not an access path.
-- =====================================================================
\echo '== 0. Indexes before perf.sql (PK/UNIQUE only) =='
SELECT tablename, indexname
FROM   pg_indexes
WHERE  schemaname = 'public'
ORDER  BY tablename, indexname;

-- Make sure the planner is working from current statistics, so the
-- before/after comparison differs only by the indexes.
ANALYZE;

-- =====================================================================
--  SECTION 1. C3 - the BEFORE plans.
--
--  Query A: tasks in one project, ordered by due date.
--           (Assignment 2's Q1 - the most common screen in the app.)
--  Query B: overdue tasks with the assignee's name.
--           (Assignment 2's Q5 - the "what needs attention" report.)
--
--  Both are captured with ANALYZE (real execution) and BUFFERS (pages
--  actually touched), because cost alone is an estimate.
-- =====================================================================
\echo ''
\echo '== 1a. BEFORE - Query A: tasks in project 1 by due date =='
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, status, due_date
FROM   tasks
WHERE  project_id = 1
ORDER  BY due_date ASC NULLS LAST;

\echo ''
\echo '== 1b. BEFORE - Query B: overdue tasks with assignee =='
EXPLAIN (ANALYZE, BUFFERS)
SELECT t.id, t.title, t.due_date, u.name AS assignee
FROM   tasks t
LEFT   JOIN users u ON u.id = t.assignee_id
WHERE  t.due_date < CURRENT_DATE
  AND  t.status  <> 'done'
ORDER  BY t.due_date;

-- =====================================================================
--  SECTION 2. W1 + W2 - create the indexes.
--
--  Five indexes. Every one is justified in NOTES.md section 2 by naming
--  the query it serves; an index with no named query is an index that
--  should not exist, because it costs disk and slows every INSERT,
--  UPDATE and DELETE on the table.
--
--  IF NOT EXISTS so this file is re-runnable.
-- =====================================================================
\echo ''
\echo '== 2. Creating indexes =='

-- W1. The required one. tasks.project_id is a foreign key with no index.
--     Serves: Q1 (tasks in a project), Q7 (projects with no tasks), and
--     the ON DELETE CASCADE from projects - without this index, deleting
--     a project has to sequentially scan tasks to find the children.
CREATE INDEX IF NOT EXISTS idx_tasks_project_id
    ON tasks (project_id);

-- W2a. tasks.status - Q2 groups by it, Q5 and Q6 filter on it.
--      Caveat recorded in NOTES.md: only three distinct values, so this
--      is low-cardinality and the planner will often prefer a scan.
CREATE INDEX IF NOT EXISTS idx_tasks_status
    ON tasks (status);

-- W2b. tasks.assignee_id - another unindexed foreign key. Serves Q3
--      (tasks per user), Q5 (join to users) and Q6 (done per user), plus
--      the ON DELETE SET NULL when a user is removed.
CREATE INDEX IF NOT EXISTS idx_tasks_assignee_id
    ON tasks (assignee_id);

-- W2c. tasks.due_date - Q1 sorts on it, Q5 filters a range on it. A
--      b-tree serves both: it can supply rows already in order, letting
--      the planner skip the Sort node entirely once the table is big
--      enough to make that worthwhile.
CREATE INDEX IF NOT EXISTS idx_tasks_due_date
    ON tasks (due_date);

-- W2d. task_tags.tag_id - the composite PK (task_id, tag_id) already
--      indexes task_id as its leftmost column, so "tags for a task" is
--      covered. The reverse direction, "tasks carrying this tag" (Q4),
--      is NOT: tag_id is the second column and cannot be used alone.
--      This is the leftmost-prefix rule, and challenge X1 proves it.
CREATE INDEX IF NOT EXISTS idx_task_tags_tag_id
    ON task_tags (tag_id);

-- Refresh statistics so section 3 compares like with like.
ANALYZE;

\echo ''
\echo '== 2b. Indexes now present =='
SELECT tablename, indexname
FROM   pg_indexes
WHERE  schemaname = 'public'
  AND  indexname LIKE 'idx_%'
ORDER  BY tablename, indexname;

-- =====================================================================
--  SECTION 3. C3 - the AFTER plans. Same two queries, unchanged.
--
--  EXPECT NO IMPROVEMENT HERE. Fifteen rows live in a single 8 kB page,
--  so a sequential scan reads one page while an index scan would read
--  the index pages AND then the table page. Scanning really is cheaper
--  and the planner is right to ignore the index.
--
--  That is the lesson, not a failure. Challenge X2 re-runs the same
--  comparison at 20,000 rows, where the index wins decisively.
-- =====================================================================
\echo ''
\echo '== 3a. AFTER - Query A: tasks in project 1 by due date =='
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title, status, due_date
FROM   tasks
WHERE  project_id = 1
ORDER  BY due_date ASC NULLS LAST;

\echo ''
\echo '== 3b. AFTER - Query B: overdue tasks with assignee =='
EXPLAIN (ANALYZE, BUFFERS)
SELECT t.id, t.title, t.due_date, u.name AS assignee
FROM   tasks t
LEFT   JOIN users u ON u.id = t.assignee_id
WHERE  t.due_date < CURRENT_DATE
  AND  t.status  <> 'done'
ORDER  BY t.due_date;

-- Proof that the index is usable and the planner is choosing, not
-- failing: force it off and watch the estimated cost. If the forced-scan
-- cost is LOWER, the planner's preference for Seq Scan was correct.
\echo ''
\echo '== 3c. Is the planner choosing, or is the index unusable? =='
\echo '-- forcing the index on, to show it CAN be used:'
SET enable_seqscan = off;
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title FROM tasks WHERE project_id = 1;
RESET enable_seqscan;

\echo '-- and the planner free choice again, for the cost comparison:'
EXPLAIN
SELECT id, title FROM tasks WHERE project_id = 1;

-- =====================================================================
--  SECTION 4. C1 - a realistic multi-statement transaction.
--
--  Scenario: user 4 (Daniyal) is leaving project 1. Two writes must both
--  happen, or neither:
--      1. reassign every task of his in that project to user 2
--      2. delete his project_members row
--
--  If write 1 succeeded and write 2 failed, he would keep access to a
--  project he no longer works on. If write 2 succeeded and write 1
--  failed, his tasks would point at someone with no membership. Neither
--  half is a valid state - which is precisely what a transaction is for.
-- =====================================================================
\echo ''
\echo '== 4. C1 - transaction: reassign tasks, then drop the membership =='

\echo '-- before:'
SELECT (SELECT count(*) FROM tasks
         WHERE assignee_id = 4 AND project_id = 1)            AS tasks_of_user4_in_p1,
       (SELECT count(*) FROM tasks
         WHERE assignee_id = 2 AND project_id = 1)            AS tasks_of_user2_in_p1,
       (SELECT count(*) FROM project_members
         WHERE user_id = 4 AND project_id = 1)                AS membership_rows;

BEGIN;

UPDATE tasks
SET    assignee_id = 2
WHERE  assignee_id = 4
  AND  project_id  = 1;

DELETE FROM project_members
WHERE  user_id = 4
  AND  project_id = 1;

COMMIT;

\echo '-- after COMMIT: tasks moved to user 2 AND the membership row is gone:'
SELECT (SELECT count(*) FROM tasks
         WHERE assignee_id = 4 AND project_id = 1)            AS tasks_of_user4_in_p1,
       (SELECT count(*) FROM tasks
         WHERE assignee_id = 2 AND project_id = 1)            AS tasks_of_user2_in_p1,
       (SELECT count(*) FROM project_members
         WHERE user_id = 4 AND project_id = 1)                AS membership_rows;

-- Put the seed back so this file is re-runnable and so the C2 demo below
-- starts from the documented state.
\echo '-- restoring the seed state:'
BEGIN;
UPDATE tasks SET assignee_id = 4 WHERE id IN (8);
INSERT INTO project_members (user_id, project_id, role)
VALUES (4, 1, 'viewer')
ON CONFLICT (user_id, project_id) DO NOTHING;
COMMIT;

-- =====================================================================
--  SECTION 5. C2 - ROLLBACK leaves the data exactly as it was.
--
--  You only really believe in atomicity after watching a rollback undo a
--  half-finished change. Counts are taken before, the transaction does
--  real damage, then ROLLBACK, then the counts are taken again. The two
--  sets must be identical.
-- =====================================================================
\echo ''
\echo '== 5. C2 - rollback demo =='

\echo '-- BEFORE the transaction:'
SELECT (SELECT count(*) FROM tasks)           AS tasks,
       (SELECT count(*) FROM project_members) AS members,
       (SELECT count(*) FROM comments)        AS comments,
       (SELECT count(*) FROM task_tags)       AS task_tags;

BEGIN;

-- Deliberate destruction: delete a whole project, which cascades to its
-- tasks, and those tasks cascade to their task_tags and comments.
DELETE FROM projects WHERE id = 2;
-- ...and move every remaining task to one person.
UPDATE tasks SET assignee_id = 1;

\echo '-- INSIDE the transaction, mid-damage (this is what would be lost):'
SELECT (SELECT count(*) FROM tasks)           AS tasks,
       (SELECT count(*) FROM project_members) AS members,
       (SELECT count(*) FROM comments)        AS comments,
       (SELECT count(*) FROM task_tags)       AS task_tags;

ROLLBACK;

\echo '-- AFTER ROLLBACK - must match the BEFORE row exactly:'
SELECT (SELECT count(*) FROM tasks)           AS tasks,
       (SELECT count(*) FROM project_members) AS members,
       (SELECT count(*) FROM comments)        AS comments,
       (SELECT count(*) FROM task_tags)       AS task_tags;

-- Machine-checked, so nobody has to compare the two rows by eye.
DO $$
DECLARE t int; m int; c int; tt int;
BEGIN
    SELECT count(*) INTO t  FROM tasks;
    SELECT count(*) INTO m  FROM project_members;
    SELECT count(*) INTO c  FROM comments;
    SELECT count(*) INTO tt FROM task_tags;

    IF t = 15 AND m = 10 AND c = 10 AND tt = 23 THEN
        RAISE NOTICE 'PASS: ROLLBACK restored the seed exactly (15 tasks, 10 memberships, 10 comments, 23 task_tags)';
    ELSE
        RAISE EXCEPTION 'FAIL: after ROLLBACK the counts are % / % / % / % - expected 15 / 10 / 10 / 23', t, m, c, tt;
    END IF;
END $$;

\echo ''
\echo '=============================================================='
\echo ' perf.sql complete. Plans, transaction and rollback captured.'
\echo ' Readings and index justifications are in NOTES.md.'
\echo ' Challenges: challenge/x1_composite_index.sql,'
\echo '             challenge/x2_scale_test.sql,'
\echo '             challenge/x3_lost_update.sql'
\echo '=============================================================='
