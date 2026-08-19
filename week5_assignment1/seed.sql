-- =====================================================================
--  CMIT Internship Program - Week 5, Assignment 1: Schema & seed
--  File: seed.sql   (problem C3)
--
--  Minimums required by the brief, and what this file actually loads:
--       users            >= 6    ->  6
--       projects         >= 3    ->  3
--       project_members  >= 6    -> 10   (all four roles represented)
--       tasks            >= 15   -> 15
--       tags             >= 6    ->  6
--       task_tags        >= 20   -> 23
--       comments         >= 10   -> 10
--
--  Special cases the Assignment 2 queries need (all present):
--    (a) tasks with assignee_id = NULL              -> tasks 6 and 13
--    (b) a past due_date on a task that is NOT done -> tasks 8, 13, 15
--        ...and a past due_date on a task that IS done (must never show
--           up in the overdue query)                -> tasks 1,2,3,5,9,12,14
--    (c) a project with zero tasks                  -> project 3 (Cirrus)
--    (d) a user with zero tasks                     -> user 6 (Usman)
--    (e) tasks with NULL due_date (Q1 NULLS LAST)   -> tasks 7 and 11
--    (f) tasks with zero tags (Q8 denominator)      -> tasks 6 and 11
--    (g) tasks with zero comments (Q9)              -> 9 of the 15 tasks
--    (h) a deliberate tie for 3rd place on done-task count (Assignment 2
--        challenge X1): Ayesha 3 done, Bilal 2 done, then Fatima 1 and
--        Hina 1 tie at third; Daniyal has 0 done.
--
--  due_date is written relative to CURRENT_DATE on purpose. A hard-coded
--  '2026-08-05' is "overdue" today and "overdue" forever, but a hard-coded
--  future date silently becomes overdue next month and quietly breaks the
--  overdue query's test data. Relative dates keep the seed honest whenever
--  it is re-run.
--
--  Run with:  psql -v ON_ERROR_STOP=1 -f seed.sql   (after schema.sql)
-- =====================================================================

-- Idempotent: wipes any previous seed and resets the identity sequences,
-- so seed.sql can be re-run without rebuilding the schema. On a freshly
-- created schema this is a no-op.
TRUNCATE comments, task_tags, tags, tasks, project_members, projects, users
    RESTART IDENTITY CASCADE;

-- ---------------------------------------------------------------------
-- users  (6)
--   user 6 (Usman) is never assigned a task and never writes a comment -
--   he is the "zero tasks must still appear" case for Q3.
-- ---------------------------------------------------------------------
INSERT INTO users (id, name, email) VALUES
    (1, 'Ayesha Khan',  'ayesha.khan@example.com'),
    (2, 'Bilal Ahmed',  'bilal.ahmed@example.com'),
    (3, 'Fatima Noor',  'fatima.noor@example.com'),
    (4, 'Daniyal Raza', 'daniyal.raza@example.com'),
    (5, 'Hina Saeed',   'hina.saeed@example.com'),
    (6, 'Usman Tariq',  'usman.tariq@example.com');

-- ---------------------------------------------------------------------
-- projects  (3)
--   project 3 (Cirrus) deliberately has no tasks at all - it is the row
--   Q7 ("projects with no tasks") must return.
-- ---------------------------------------------------------------------
INSERT INTO projects (id, name, owner_id) VALUES
    (1, 'Apollo Web Platform',  1),
    (2, 'Beacon Mobile App',    2),
    (3, 'Cirrus Data Pipeline', 3);

-- ---------------------------------------------------------------------
-- project_members  (10 rows, a mix of all four roles)
--   Note the owner role row mirrors projects.owner_id; the membership
--   table is what Phase 4 authorises against.
-- ---------------------------------------------------------------------
INSERT INTO project_members (user_id, project_id, role) VALUES
    (1, 1, 'owner'),
    (2, 1, 'admin'),
    (3, 1, 'member'),
    (4, 1, 'viewer'),
    (2, 2, 'owner'),
    (3, 2, 'admin'),
    (5, 2, 'member'),
    (1, 2, 'viewer'),
    (3, 3, 'owner'),
    (6, 3, 'viewer');

-- ---------------------------------------------------------------------
-- tasks  (15)   projects 1 and 2 only; project 3 stays empty on purpose
-- ---------------------------------------------------------------------
INSERT INTO tasks (id, title, description, status, priority, project_id, assignee_id, due_date) VALUES
    -- Apollo Web Platform (project 1)
    (1,  'Design database schema',
         'Tables, keys and constraints for the task domain.',
         'done',        5, 1, 1,    CURRENT_DATE - 38),
    (2,  'Set up CI pipeline',
         'Lint, typecheck and test on every pull request.',
         'done',        4, 1, 1,    CURRENT_DATE - 33),
    (3,  'Write API contract',
         'Agree request/response shapes before coding.',
         'done',        3, 1, 1,    CURRENT_DATE - 28),
    (4,  'Build login page',
         'Form, validation and error states.',
         'in_progress', 4, 1, 2,    CURRENT_DATE + 8),
    (5,  'Fix pagination bug',
         'Page 2 repeated the last row of page 1.',
         'done',        2, 1, 2,    CURRENT_DATE - 16),
    (6,  'Add audit logging',
         'Nobody picked this up yet - unassigned on purpose.',
         'todo',        3, 1, NULL, CURRENT_DATE + 15),   -- (a) NULL assignee
    (7,  'Refactor task service',
         'No deadline agreed yet - NULL due_date on purpose.',
         'todo',        3, 1, 3,    NULL),                -- (e) NULL due_date
    (8,  'Upgrade PostgreSQL to 16',
         'Past its due date and still open.',
         'todo',        5, 1, 4,    CURRENT_DATE - 12),   -- (b) overdue, not done
    (9,  'Archive old projects',
         'Past its due date but finished - must NOT count as overdue.',
         'done',        1, 1, 3,    CURRENT_DATE - 7),

    -- Beacon Mobile App (project 2)
    (10, 'Push notification service',
         'APNs and FCM behind one interface.',
         'in_progress', 4, 2, 2,    CURRENT_DATE + 13),
    (11, 'Onboarding walkthrough',
         'Three-screen intro; no date and no tags on purpose.',
         'todo',        2, 2, 5,    NULL),                -- (e) NULL due_date
    (12, 'Crash reporting integration',
         'Symbolicated stack traces in the dashboard.',
         'done',        3, 2, 5,    CURRENT_DATE - 20),
    (13, 'Offline mode spike',
         'Overdue AND unassigned - the row that decides whether Q5 uses '
         'an INNER JOIN or a LEFT JOIN to users.',
         'todo',        3, 2, NULL, CURRENT_DATE - 9),    -- (a) + (b)
    (14, 'App store screenshots',
         'Six devices, light and dark.',
         'done',        2, 2, 2,    CURRENT_DATE - 5),
    (15, 'Accessibility audit',
         'Overdue and in progress.',
         'in_progress', 5, 2, 4,    CURRENT_DATE - 3);    -- (b) overdue, not done

-- ---------------------------------------------------------------------
-- tags  (6)
-- ---------------------------------------------------------------------
INSERT INTO tags (id, name) VALUES
    (1, 'bug'),
    (2, 'feature'),
    (3, 'backend'),
    (4, 'frontend'),
    (5, 'urgent'),
    (6, 'tech-debt');

-- ---------------------------------------------------------------------
-- task_tags  (23 rows)
--   Task 8 carries three tags and tag 3 (backend) sits on six tasks -
--   both directions of the many-to-many are exercised.
--   Tasks 6 and 11 carry NO tags, which is what makes Q8's average
--   (tags per task) wrong if it is written with an INNER JOIN.
-- ---------------------------------------------------------------------
INSERT INTO task_tags (task_id, tag_id) VALUES
    (1, 3), (1, 6),
    (2, 3), (2, 6),
    (3, 3), (3, 2),
    (4, 4), (4, 2),
    (5, 1), (5, 4),
    -- task 6: no tags
    (7, 6), (7, 3),
    (8, 5), (8, 3), (8, 6),
    (9, 6),
    (10, 3), (10, 2),
    -- task 11: no tags
    (12, 1),
    (13, 2),
    (14, 4),
    (15, 5), (15, 4);

-- ---------------------------------------------------------------------
-- comments  (10)
--   Spread over 6 tasks, so 9 of the 15 tasks have zero comments and Q9
--   has something to report a 0 for.
-- ---------------------------------------------------------------------
INSERT INTO comments (id, task_id, author_id, body) VALUES
    (1,  1,  2, 'Composite PK on the join table looks right to me.'),
    (2,  1,  3, 'Added ON DELETE CASCADE for task_tags as well.'),
    (3,  4,  1, 'Please handle the 401 case before merging.'),
    (4,  4,  2, 'Done - error banner now shows the server message.'),
    (5,  4,  5, 'Small nit: the submit button loses focus on error.'),
    (6,  5,  1, 'Reproduced on staging with 27 rows.'),
    (7,  8,  1, 'Blocked on the maintenance window.'),
    (8,  8,  4, 'Ops booked Saturday 02:00 for the upgrade.'),
    (9,  10, 5, 'FCM credentials are in the shared vault.'),
    (10, 12, 2, 'Release build now uploads dSYMs automatically.');

-- ---------------------------------------------------------------------
-- Because the rows above supply explicit ids, the identity sequences are
-- still sitting at 1. Fast-forward them so the next plain INSERT (with no
-- id) does not collide with a seeded row.
-- ---------------------------------------------------------------------
DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['users', 'projects', 'tasks', 'tags', 'comments'] LOOP
        EXECUTE format(
            'SELECT setval(pg_get_serial_sequence(%L, ''id''), (SELECT max(id) FROM %I))',
            t, t);
    END LOOP;
    RAISE NOTICE 'seed loaded: % users, % projects, % memberships, % tasks, % tags, % task_tags, % comments',
        (SELECT count(*) FROM users), (SELECT count(*) FROM projects),
        (SELECT count(*) FROM project_members), (SELECT count(*) FROM tasks),
        (SELECT count(*) FROM tags), (SELECT count(*) FROM task_tags),
        (SELECT count(*) FROM comments);
END $$;
