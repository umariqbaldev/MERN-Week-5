-- =====================================================================
--  Week 5, Assignment 3 - CHALLENGE X3  (optional, extra marks)
--
--  "Two transactions read the same tasks.priority and both write
--   priority + 1. Explain why the final value ends up +1 instead of +2,
--   then fix it with SELECT ... FOR UPDATE."
--
--  This is the LOST UPDATE anomaly, and it is the concurrency bug that
--  bites real applications most often - a read-modify-write cycle where
--  the read and the write are separate round trips.
--
--  Run this file to set the row up and to see the explanation, but the
--  demonstration itself needs TWO psql sessions typing in turn. The
--  script below cannot do it alone: a single connection cannot interleave
--  with itself, which is exactly why concurrency bugs never show up in
--  single-session testing.
--
--  Run:  psql -v ON_ERROR_STOP=1 -d taskmgr -f challenge/x3_lost_update.sql
--        ...then follow the two-session steps it prints.
-- =====================================================================

\pset pager off

\echo '== X3.0 Reset task 1 to a known priority =='
UPDATE tasks SET priority = 3 WHERE id = 1;
SELECT id, title, priority FROM tasks WHERE id = 1;

\echo ''
\echo '=============================================================='
\echo ' PART A - the BROKEN version (lost update)'
\echo '=============================================================='
\echo 'Open TWO psql windows, both connected to this database, and run'
\echo 'the steps in this order. Session A is the left window, B the right.'
\echo ''
\echo '  step  SESSION A                              SESSION B'
\echo '  ----  -------------------------------------  -------------------------------------'
\echo '   1    BEGIN;'
\echo '   2    SELECT priority FROM tasks'
\echo '        WHERE id = 1;        -- reads 3'
\echo '   3                                           BEGIN;'
\echo '   4                                           SELECT priority FROM tasks'
\echo '                                               WHERE id = 1;        -- ALSO reads 3'
\echo '   5    UPDATE tasks SET priority = 3 + 1'
\echo '        WHERE id = 1;        -- writes 4'
\echo '   6    COMMIT;'
\echo '   7                                           UPDATE tasks SET priority = 3 + 1'
\echo '                                               WHERE id = 1;        -- writes 4 again'
\echo '   8                                           COMMIT;'
\echo ''
\echo '  Then:  SELECT priority FROM tasks WHERE id = 1;   -->  4, not 5'
\echo ''

-- ---------------------------------------------------------------------
--  WHY IT HAPPENS
--
--  Both sessions read 3 at steps 2 and 4. Neither read took a lock -
--  a plain SELECT in PostgreSQL's default READ COMMITTED isolation takes
--  no row lock at all, because readers never block readers.
--
--  So both sessions computed "3 + 1 = 4" in their own memory. Session A
--  wrote 4. Session B then wrote 4 as well, overwriting A's value with
--  the same number. Two increments were applied; one was silently lost.
--
--  The database did nothing wrong. Neither transaction violated any
--  constraint, no error was raised, and both COMMITs succeeded. The bug
--  is in the shape of the application logic: the value was decided
--  outside the database, using a number that had gone stale by the time
--  the write happened.
--
--  Note step 7 does not even block. Session A had already committed by
--  then, so its row lock was released. If B's UPDATE had arrived while A
--  was still open, B would have waited at step 7 - and then, on
--  READ COMMITTED, re-read the row and still written its stale 4.
-- ---------------------------------------------------------------------

\echo '=============================================================='
\echo ' PART B - the FIX: SELECT ... FOR UPDATE'
\echo '=============================================================='
\echo 'Same two windows, same order, one word different at step 2.'
\echo ''
\echo '  step  SESSION A                              SESSION B'
\echo '  ----  -------------------------------------  -------------------------------------'
\echo '   1    BEGIN;'
\echo '   2    SELECT priority FROM tasks'
\echo '        WHERE id = 1 FOR UPDATE;   -- reads 3'
\echo '        -- and LOCKS the row'
\echo '   3                                           BEGIN;'
\echo '   4                                           SELECT priority FROM tasks'
\echo '                                               WHERE id = 1 FOR UPDATE;'
\echo '                                               -- BLOCKS here, waiting for A'
\echo '   5    UPDATE tasks SET priority = 3 + 1'
\echo '        WHERE id = 1;'
\echo '   6    COMMIT;                                -- B now unblocks'
\echo '   7                                           -- ...and its SELECT returns 4,'
\echo '                                               --    not the stale 3'
\echo '   8                                           UPDATE tasks SET priority = 4 + 1'
\echo '                                               WHERE id = 1;'
\echo '   9                                           COMMIT;'
\echo ''
\echo '  Then:  SELECT priority FROM tasks WHERE id = 1;   -->  5. Both counted.'
\echo ''

-- ---------------------------------------------------------------------
--  WHY THE FIX WORKS
--
--  FOR UPDATE takes the same row-level exclusive lock an UPDATE would,
--  but takes it at read time. Session B's SELECT ... FOR UPDATE cannot
--  proceed until A's transaction ends, so the read-modify-write cycles
--  are serialised instead of overlapping.
--
--  The critical detail: when B unblocks, READ COMMITTED re-reads the row
--  and B's SELECT returns 4 - the value A committed - not the 3 it would
--  have seen a moment earlier. B therefore computes 4 + 1 = 5. The lock
--  did not just prevent a conflict; it made B's read correct.
--
--  THREE OTHER WAYS TO FIX IT, and when each is right:
--
--   1. Do the arithmetic in the database:
--          UPDATE tasks SET priority = priority + 1 WHERE id = 1;
--      No separate read, so nothing can go stale. This is the best fix
--      whenever the new value is a pure function of the old one, and it
--      needs no explicit lock at all - a single UPDATE statement is
--      atomic. Prefer this when you can.
--
--   2. SERIALIZABLE isolation:
--          BEGIN ISOLATION LEVEL SERIALIZABLE;
--      The second transaction fails at COMMIT with a serialization
--      failure (SQLSTATE 40001) rather than silently losing the update.
--      Correct, but it moves the burden to the application, which must
--      catch 40001 and retry the whole transaction.
--
--   3. Optimistic locking - add a version column and write
--          WHERE id = 1 AND version = <the version you read>
--      then check the affected row count. No locks held between the read
--      and the write, which suits long "think time" (a user editing a
--      form for minutes). This is what TypeORM's @VersionColumn does,
--      which is why it is worth knowing before Week 6.
--
--  WHEN FOR UPDATE IS THE RIGHT CHOICE: the new value depends on more
--  than the old one - other rows, application rules, an external call -
--  so option 1 is unavailable, and the transaction is short enough that
--  holding a lock is cheap.
--
--  COST: FOR UPDATE serialises access to that row. Every other
--  transaction wanting it waits. Lock it as late as possible, hold it as
--  briefly as possible, and always lock rows in a consistent order
--  across your codebase - two transactions locking the same two rows in
--  opposite orders is a deadlock. PostgreSQL detects deadlocks and kills
--  one transaction with SQLSTATE 40P01, so it is survivable, but only if
--  the application retries.
-- ---------------------------------------------------------------------

\echo '=============================================================='
\echo ' MEASURED RESULT (see NOTES.md section 7)'
\echo '   broken version:  3 -> 4   (one increment lost)'
\echo '   FOR UPDATE:      3 -> 5   (both increments counted)'
\echo '=============================================================='

-- ---------------------------------------------------------------------
--  Appendix: reproducing this WITHOUT typing in two windows.
--
--  Two shell background jobs, each its own connection. This is how the
--  numbers in NOTES.md section 7 were produced - a real race, not a
--  narrated one. From bash (or Git Bash on Windows):
--
--    psql -d taskmgr -c "UPDATE tasks SET priority=3 WHERE id=1;"
--
--    # BROKEN: both read 3, both write 4
--    (psql -d taskmgr -c "BEGIN;" -c "SELECT priority FROM tasks WHERE id=1;" \
--          -c "SELECT pg_sleep(1);" \
--          -c "UPDATE tasks SET priority=3+1 WHERE id=1;" -c "COMMIT;") &
--    (sleep 0.2; psql -d taskmgr -c "BEGIN;" -c "SELECT priority FROM tasks WHERE id=1;" \
--          -c "SELECT pg_sleep(1);" \
--          -c "UPDATE tasks SET priority=3+1 WHERE id=1;" -c "COMMIT;") &
--    wait
--    psql -d taskmgr -c "SELECT priority FROM tasks WHERE id=1;"   -- 4
--
--  For the FOR UPDATE version, put these four lines in a file and run it
--  twice concurrently the same way:
--
--    BEGIN;
--    SELECT priority FROM tasks WHERE id = 1 FOR UPDATE;
--    SELECT pg_sleep(1);
--    UPDATE tasks SET priority = (SELECT priority FROM tasks WHERE id = 1) + 1
--     WHERE id = 1;
--    COMMIT;
--
--  Final value: 5.
-- ---------------------------------------------------------------------
