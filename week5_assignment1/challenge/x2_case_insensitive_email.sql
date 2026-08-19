-- =====================================================================
--  Week 5, Assignment 1 - CHALLENGE X2  (optional, extra marks)
--
--  "Make users.email unique in a way that ignores upper and lower case,
--   so A@x.com and a@x.com cannot both exist."
--
--  Why the plain UNIQUE in schema.sql is not enough: 'A@x.com' and
--  'a@x.com' are two different strings, so the b-tree happily stores both
--  and two accounts end up owning one mailbox.
--
--  Run on top of schema.sql + seed.sql:
--      psql -v ON_ERROR_STOP=1 -f challenge/x2_case_insensitive_email.sql
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Show the hole first: without the expression index, both spellings
--    are accepted. Run inside a transaction and roll it back.
-- ---------------------------------------------------------------------
\echo '-- BEFORE: plain UNIQUE(email) lets both spellings in'
BEGIN;
INSERT INTO users (name, email) VALUES ('Case Test Upper', 'A@x.com');
INSERT INTO users (name, email) VALUES ('Case Test Lower', 'a@x.com');
SELECT id, name, email FROM users WHERE lower(email) = 'a@x.com';
ROLLBACK;

-- ---------------------------------------------------------------------
-- 2. The fix: a unique index on an expression. Any existing duplicates
--    would make this CREATE fail, which is the correct behaviour - you
--    have to clean the data before you can promise the rule.
-- ---------------------------------------------------------------------
CREATE UNIQUE INDEX users_email_lower_uniq ON users (lower(email));

\echo ''
\echo '-- the index is now in place:'
SELECT indexname, indexdef FROM pg_indexes
WHERE  tablename = 'users' ORDER BY indexname;

-- ---------------------------------------------------------------------
-- 3. CHECK from the brief: after inserting A@x.com, inserting a@x.com is
--    rejected. Both directions are tested, then rolled back.
-- ---------------------------------------------------------------------
\echo ''
BEGIN;
DO $$
BEGIN
    INSERT INTO users (name, email) VALUES ('Case Test Upper', 'A@x.com');
    RAISE NOTICE 'PASS: A@x.com inserted';

    BEGIN
        INSERT INTO users (name, email) VALUES ('Case Test Lower', 'a@x.com');
        RAISE EXCEPTION 'FAIL: a@x.com was ACCEPTED alongside A@x.com';
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'PASS: a@x.com rejected -> %', SQLERRM;
    END;

    BEGIN
        INSERT INTO users (name, email) VALUES ('Case Test Mixed', 'a@X.CoM');
        RAISE EXCEPTION 'FAIL: a@X.CoM was ACCEPTED as well';
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'PASS: a@X.CoM also rejected -> %', SQLERRM;
    END;

    -- a genuinely different address is of course still fine
    BEGIN
        INSERT INTO users (name, email) VALUES ('Different Person', 'b@x.com');
        RAISE NOTICE 'PASS: b@x.com still accepted';
    END;
END $$;
ROLLBACK;

\echo ''
\echo '-- a lookup must be written with the same expression to be indexable.'
\echo '-- (At 6 rows the planner still picks a Seq Scan - scanning really is'
\echo '--  cheaper. The index is here for the UNIQUE guarantee first; see'
\echo '--  Assignment 3 for the same lesson measured properly.)'
EXPLAIN (COSTS OFF) SELECT * FROM users WHERE lower(email) = 'ayesha.khan@example.com';

-- ---------------------------------------------------------------------
--  DESIGN NOTES
--
--  * The expression index is the portable answer: no extension needed, and
--    it also serves as a fast lookup path - but only for queries written as
--    WHERE lower(email) = lower($1). A query written WHERE email = $1 will
--    NOT use it, so the login query has to be written to match.
--  * citext is the alternative: CREATE EXTENSION citext; then email CITEXT
--    with a plain UNIQUE, and every comparison is case-insensitive for
--    free. It needs the extension installed (awkward on some managed
--    hosts), and TypeORM needs the column type declared explicitly, so for
--    Week 6 the expression index is the lower-friction choice.
--  * Best of both, and what a real signup form should do: normalise on the
--    way in (store the address lower-cased) AND keep this index as the
--    guarantee. Normalising alone is a rule that lives in application code,
--    which is exactly the kind of promise this week is about moving into
--    the database.
--  * Note the local part of an email address is technically case-sensitive
--    per RFC 5321; every mail provider that matters treats it as
--    case-insensitive, and one account per mailbox is the product rule we
--    actually want.
--
--  Cleanup (uncomment if you want to drop the index again):
--  DROP INDEX users_email_lower_uniq;
-- ---------------------------------------------------------------------
