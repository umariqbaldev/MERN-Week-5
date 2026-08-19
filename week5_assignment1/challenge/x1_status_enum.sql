-- =====================================================================
--  Week 5, Assignment 1 - CHALLENGE X1  (optional, extra marks)
--
--  "Replace the status CHECK with a Postgres ENUM type."
--
--  This file is a migration that runs ON TOP of schema.sql + seed.sql, so
--  the graded required schema stays exactly as the brief specifies and the
--  ENUM variant can be demonstrated, checked, and reverted.
--
--  Run:      psql -v ON_ERROR_STOP=1 -f challenge/x1_status_enum.sql
--  Revert:   the last section of this file (commented out) shows how.
--
--  The 3-5 line write-up required for the PR description is in
--  PR_DESCRIPTION.md; the same text is repeated at the bottom of this file
--  so the reasoning travels with the SQL.
-- =====================================================================

\echo '-- before: status is TEXT guarded by a CHECK'
SELECT format_type(a.atttypid, a.atttypmod) AS status_type
FROM   pg_attribute a
WHERE  a.attrelid = 'tasks'::regclass AND a.attname = 'status';

BEGIN;

-- 1. The type itself. The order of the labels is the sort order Postgres
--    will use for ORDER BY status, which is a real bonus over TEXT:
--    'in_progress' < 'todo' alphabetically, but here todo sorts first.
CREATE TYPE task_status AS ENUM ('todo', 'in_progress', 'done');

-- 2. The CHECK is now redundant - the type is the rule.
ALTER TABLE tasks DROP CONSTRAINT tasks_status_check;

-- 3. Convert the column. The DEFAULT has to be dropped first because it is
--    a text literal that no longer matches the column type.
ALTER TABLE tasks ALTER COLUMN status DROP DEFAULT;
ALTER TABLE tasks
    ALTER COLUMN status TYPE task_status
    USING status::task_status;                  -- fails loudly on any bad row
ALTER TABLE tasks ALTER COLUMN status SET DEFAULT 'todo'::task_status;

COMMIT;

\echo ''
\echo '-- after: status is the task_status ENUM'
SELECT format_type(a.atttypid, a.atttypmod) AS status_type
FROM   pg_attribute a
WHERE  a.attrelid = 'tasks'::regclass AND a.attname = 'status';

SELECT enumlabel AS legal_value, enumsortorder AS sort_order
FROM   pg_enum
WHERE  enumtypid = 'task_status'::regtype
ORDER  BY enumsortorder;

\echo ''
\echo '-- CHECK: bad status values are still rejected, good ones still work'
DO $$
BEGIN
    BEGIN
        INSERT INTO tasks (title, status, priority, project_id)
        VALUES ('bad status under ENUM', 'blocked', 3, 2);
        RAISE EXCEPTION 'FAIL: status = ''blocked'' was ACCEPTED';
    EXCEPTION WHEN invalid_text_representation THEN
        -- note the different SQLSTATE: 22P02, not 23514. Any application
        -- that pattern-matched on "check constraint violated" must change.
        RAISE NOTICE 'PASS: ''blocked'' rejected by the ENUM (SQLSTATE 22P02) -> %', SQLERRM;
    END;

    BEGIN
        INSERT INTO tasks (title, status, priority, project_id)
        VALUES ('good status under ENUM', 'in_progress', 3, 2);
        RAISE NOTICE 'PASS: ''in_progress'' still accepted';
        RAISE EXCEPTION 'rollback_marker';
    EXCEPTION WHEN raise_exception THEN NULL;
    END;
END $$;

\echo ''
\echo '-- bonus the CHECK could not give us: ENUM sorts in workflow order'
SELECT status, count(*) FROM tasks GROUP BY status ORDER BY status;

-- ---------------------------------------------------------------------
--  WHAT YOU GAIN / WHAT GETS HARDER  (the required 3-5 lines)
--
--  Gain: the legal set of values now lives in one named type instead of
--  being copy-pasted into every CHECK, ORDER BY status follows the real
--  workflow order (todo -> in_progress -> done) rather than the alphabet,
--  the value is stored as a 4-byte OID rather than a string, and the type
--  is introspectable - TypeORM, code generators and GUI clients can read
--  the label list and build a dropdown from it.
--
--  Harder later: adding a value is DDL on a shared type, not a one-line
--  constraint swap. ADD VALUE cannot be rolled back inside a transaction
--  block before PG 12 and still cannot be used in the same transaction
--  that then inserts the new label; REMOVING or RENAMING a label needs the
--  full create-new-type / ALTER TYPE USING / drop-old-type dance across
--  every dependent column. Ordering a new label mid-list requires
--  BEFORE/AFTER, and the error class changes from 23514 (check_violation)
--  to 22P02 (invalid_text_representation), so any code that matched on the
--  old SQLSTATE breaks.
--
--  Verdict for this project: keep the CHECK for Week 5. The status set is
--  young and likely to gain values ('blocked', 'cancelled') before Phase 4,
--  and a CHECK is one ALTER away. A lookup table (task_statuses with an FK)
--  is the third option and the one to reach for if statuses ever need
--  attributes of their own - a label, a colour, a sort weight.
-- ---------------------------------------------------------------------

-- ---------------------------------------------------------------------
--  REVERT (uncomment to go back to TEXT + CHECK)
-- ---------------------------------------------------------------------
-- BEGIN;
-- ALTER TABLE tasks ALTER COLUMN status DROP DEFAULT;
-- ALTER TABLE tasks ALTER COLUMN status TYPE TEXT USING status::text;
-- ALTER TABLE tasks ALTER COLUMN status SET DEFAULT 'todo';
-- ALTER TABLE tasks ADD CONSTRAINT tasks_status_check
--     CHECK (status IN ('todo', 'in_progress', 'done'));
-- DROP TYPE task_status;
-- COMMIT;
