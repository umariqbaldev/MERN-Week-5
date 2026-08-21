-- =====================================================================
--  Week 5, Assignment 3 - CHALLENGE X1  (optional, extra marks)
--
--  "Create a composite index on (project_id, status) and show that
--   column order matters."
--
--  THE LEFTMOST-PREFIX RULE: a b-tree index on (a, b) is sorted by a
--  first, then by b within each value of a. So it can serve:
--        WHERE a = ?            (scan one contiguous stretch)
--        WHERE a = ? AND b = ?  (scan a narrower stretch inside it)
--  but NOT:
--        WHERE b = ?            (the b values are scattered throughout,
--                                so there is no stretch to scan)
--
--  Think of a phone book sorted by (surname, forename). Finding everyone
--  called "Khan" is easy. Finding everyone called "Ayesha" regardless of
--  surname means reading the whole book.
--
--  Run:  psql -v ON_ERROR_STOP=1 -d taskmgr -f challenge/x1_composite_index.sql
--
--  IMPORTANT: this test drops the single-column indexes on project_id and
--  status first. Without that the experiment proves nothing - the planner
--  would just use idx_tasks_status for the third query and you would
--  wrongly conclude the composite index had served it. Isolating the one
--  index under test is what makes this a measurement instead of a guess.
--  Both indexes are recreated at the end.
--
--  RUN THIS AFTER challenge/x2_scale_test.sql.
--  On the 15-row seed every query below comes back Seq Scan - the whole
--  table is one page, so no index can beat reading it - and the file
--  would appear to show that column order does not matter. It needs the
--  20,000 rows X2 loads for the difference to be visible. The numbers
--  quoted in NOTES.md section 5 are from the 20,015-row table.
-- =====================================================================

\pset pager off

\echo '== X1.0 Setup: isolate the composite index =='
DROP INDEX IF EXISTS idx_tasks_project_id;
DROP INDEX IF EXISTS idx_tasks_status;
CREATE INDEX IF NOT EXISTS idx_tasks_project_status ON tasks (project_id, status);
ANALYZE tasks;

SELECT indexname, indexdef
FROM   pg_indexes
WHERE  tablename = 'tasks' AND indexname LIKE 'idx_%'
ORDER  BY indexname;

\echo ''
\echo '== X1.1 WHERE project_id = ? AND status = ?  -> INDEX USED =='
\echo '-- both columns, in index order. The best case.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title FROM tasks WHERE project_id = 1 AND status = 'done';

\echo ''
\echo '== X1.2 WHERE project_id = ?  (leftmost column alone) =='
\echo '-- The rule says this CAN use the index. Whether the planner'
\echo '-- chooses to depends on selectivity - see the note at the bottom.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title FROM tasks WHERE project_id = 1;

\echo ''
\echo '== X1.3 WHERE status = ?  (second column alone) -> INDEX NOT USABLE =='
\echo '-- This is the point of the exercise. status is the second column,'
\echo '-- so its values are scattered across the whole index and there is'
\echo '-- no contiguous range to scan. Expect Seq Scan.'
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, title FROM tasks WHERE status = 'done';

\echo ''
\echo '== X1.4 Proof it is the ORDER that matters, not the columns =='
\echo '-- Build the mirror-image index on (status, project_id) and ask the'
\echo '-- same question that just failed. Now status IS the leftmost column.'
CREATE INDEX IF NOT EXISTS idx_tasks_status_project ON tasks (status, project_id);
ANALYZE tasks;
SET enable_seqscan = off;   -- ask "is it usable", separate from "is it cheapest"
EXPLAIN
SELECT id, title FROM tasks WHERE status = 'done';
RESET enable_seqscan;
DROP INDEX idx_tasks_status_project;

\echo ''
\echo '== X1.5 Forcing the composite index for status alone - the real cost =='
\echo '-- Nuance worth knowing: with seqscan disabled the planner CAN still'
\echo '-- use (project_id, status) here, but only by reading EVERY index'
\echo '-- entry and filtering - a full index scan, not a range scan. Compare'
\echo '-- its cost with X1.4, where status was the leftmost column. Same'
\echo '-- rows returned, several times the cost. That gap IS the'
\echo '-- leftmost-prefix rule expressed as a number.'
SET enable_seqscan = off;
EXPLAIN
SELECT id, title FROM tasks WHERE status = 'done';
RESET enable_seqscan;

-- ---------------------------------------------------------------------
--  Restore the indexes perf.sql created, so the two files compose.
-- ---------------------------------------------------------------------
\echo ''
\echo '== X1.6 Restoring the single-column indexes =='
CREATE INDEX IF NOT EXISTS idx_tasks_project_id ON tasks (project_id);
CREATE INDEX IF NOT EXISTS idx_tasks_status     ON tasks (status);
ANALYZE tasks;

SELECT indexname FROM pg_indexes
WHERE  tablename = 'tasks' AND indexname LIKE 'idx_%'
ORDER  BY indexname;

-- ---------------------------------------------------------------------
--  WHAT THIS ACTUALLY SHOWED  (see NOTES.md section 5 for the numbers)
--
--  X1.1 and X1.3 behave exactly as the rule predicts: both columns hit
--  the index (Bitmap Index Scan, cost 49.66), status alone falls back to
--  a Seq Scan (cost 470.19).
--
--  X1.4 vs X1.5 is the sharpest evidence. Both return the same 6,674
--  rows for status = 'done':
--        (status, project_id) - status leftmost   -> cost  78.34
--        (project_id, status) - status second     -> cost 230.40
--  Same columns, same query, order reversed, roughly 3x the cost. The
--  second index is not unusable - it is just reduced to reading every
--  entry instead of seeking to a range.
--
--  X1.2 is the honest complication. The leftmost-prefix rule says the
--  index is USABLE for project_id alone, and it is - but on this data
--  project_id = 1 matches roughly half the table, and an index that
--  returns half the rows is worse than a sequential scan. So "usable"
--  and "used" are two different questions:
--
--      usable  -> decided by the index structure (the prefix rule)
--      used    -> decided by the planner's cost estimate (selectivity)
--
--  Both matter. A composite index you designed correctly can still go
--  unused because the predicate is not selective enough, and that is not
--  a bug in the index - it is the planner being right.
--
--  DESIGN RULE OF THUMB: put the column you filter on with equality, and
--  which has the most distinct values, first. Here status has 3 distinct
--  values and project_id has 2 (after the X2 bulk load), so on this data
--  neither is selective - which is exactly why the single-column indexes
--  in perf.sql earn their place and this composite one is a demonstration
--  rather than a recommendation.
-- ---------------------------------------------------------------------
