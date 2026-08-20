-- =====================================================================
--  CMIT Internship Program - Week 5, Assignment 2: Query set
--  File: queries.sql
--  Domain: Task Management platform (schema.sql + seed.sql from
--          Assignment 1). Target: PostgreSQL 14+ (verified on 16 and 18).
--
--  Ten numbered queries, plus the two optional challenge. Each
--  query has a comment saying what it does and the trap it avoids -
--  because in every case the wrong version still runs and still returns
--  something plausible.
--
--  Problem -> query mapping:
--      W1 -> Q1        W2 -> Q2
--      C1 -> Q3        C2 -> Q4, Q5
--      C3 -> Q6, Q7    C4 -> Q8, Q9, Q10
--      Challenge X1 -> Q6b   Challenge X2 -> Q10b
--
--  HOW TO RUN
--    psql:     psql -v ON_ERROR_STOP=1 -d taskmgr -f queries.sql
--              (runs all twelve in order; each result prints in turn)
--
--    pgAdmin:  select the taskmgr database -> Tools -> Query Tool ->
--              open this file, then HIGHLIGHT ONE QUERY (from its SELECT
--              to its semicolon) and press F5. Do not press F5 with
--              nothing selected: pgAdmin runs every statement but only
--              displays the LAST one's grid, so Q1-Q10 would execute and
--              their results would be discarded.
--
--  This file contains no psql meta-commands, so it runs unmodified in
--  both tools.
-- =====================================================================

-- =====================================================================
--  WARM-UP
-- =====================================================================

-- ---------------------------------------------------------------------
-- Q1. All tasks for one project, ordered by due_date ascending, with
--     tasks that have no due date listed last.
--
--     Project 1 ('Apollo Web Platform') is used as the example project.
--
--     THE TRAP: NULL ordering is not symmetric. PostgreSQL puts NULLs
--     LAST on ASC and FIRST on DESC by default, so the same ORDER BY
--     silently changes behaviour the day someone flips the direction.
--     Saying NULLS LAST explicitly makes the intent survive that edit.
--     (Try it: swap ASC for DESC and the NULL row jumps to the top
--     unless NULLS LAST is spelled out.)
--
--     The trailing ", t.id" is a tiebreaker, so tasks sharing a due date
--     come back in the same order on every run.
-- ---------------------------------------------------------------------
SELECT t.id,
       t.title,
       t.status,
       t.priority,
       t.due_date
FROM   tasks t
WHERE  t.project_id = 1
ORDER  BY t.due_date ASC NULLS LAST, t.id;


-- ---------------------------------------------------------------------
-- Q2. The number of tasks in each status.
--
--     GROUP BY with COUNT - the aggregation you reach for most often.
--     The counts add up to the total number of tasks because status is
--     NOT NULL and CHECK-constrained, so every task falls in exactly one
--     of the three buckets. The ORDER BY is a deliberate workflow order
--     (todo -> in_progress -> done) rather than alphabetical.
-- ---------------------------------------------------------------------
SELECT t.status,
       count(*) AS task_count
FROM   tasks t
GROUP  BY t.status
ORDER  BY array_position(ARRAY['todo','in_progress','done'], t.status);


-- =====================================================================
--  CORE
-- =====================================================================

-- ---------------------------------------------------------------------
-- Q3. Every user with the number of tasks assigned to them.
--     Users with zero tasks must still appear.
--
--     THE TRAP, twice over:
--       1. INNER JOIN silently drops every user who has no tasks. The
--          query still runs and the numbers still look right - the row
--          is just gone. LEFT JOIN is the whole point of this query.
--       2. count(*) would return 1 for a user with no tasks, because the
--          LEFT JOIN produces one row with NULLs on the right-hand side
--          and count(*) counts rows. count(t.id) counts non-NULL values
--          of that column, which is 0. Both mistakes are invisible
--          unless the seed contains a user with no tasks.
-- ---------------------------------------------------------------------
SELECT u.id,
       u.name,
       count(t.id) AS task_count            -- NOT count(*)
FROM   users u
LEFT   JOIN tasks t ON t.assignee_id = u.id
GROUP  BY u.id, u.name
ORDER  BY task_count DESC, u.id;


-- ---------------------------------------------------------------------
-- Q4. All tasks that carry a given tag name, joined through task_tags.
--
--     The standard many-to-many read: tasks -> task_tags -> tags, with
--     the filter on tags.name rather than on a tag id, because a name is
--     what a caller actually has.
--
--     INNER JOINs are correct here: a task with no tags genuinely should
--     not appear in "tasks tagged urgent". This is the query that shows
--     you understand INNER vs LEFT is a decision, not a habit.
--
--     'urgent' is the example tag. Change the literal to re-run it for
--     any other tag; the project would parameterise it as $1.
-- ---------------------------------------------------------------------
SELECT t.id,
       t.title,
       t.status,
       t.priority,
       g.name AS tag
FROM   tasks t
JOIN   task_tags tt ON tt.task_id = t.id
JOIN   tags      g  ON g.id       = tt.tag_id
WHERE  g.name = 'urgent'
ORDER  BY t.priority DESC, t.id;


-- ---------------------------------------------------------------------
-- Q5. All overdue tasks - due_date in the past and status not 'done' -
--     together with the assignee's name.
--
--     Two decisions worth stating out loud:
--
--     1. status <> 'done' rather than status IN ('todo','in_progress').
--        Equivalent today; the <> version keeps working on the day a
--        fourth status is added. Note that <> is NULL-safe here only
--        because status is NOT NULL - if it were nullable, a NULL status
--        would fail the comparison and the row would vanish.
--
--     2. LEFT JOIN to users, not INNER JOIN. An overdue task with NO
--        assignee is the most urgent row on this report - nobody is
--        looking at it. An INNER JOIN would hide exactly the task that
--        most needs attention. The seed contains such a task on purpose
--        (task 13, 'Offline mode spike'), so the difference is visible.
--        coalesce() labels it rather than showing an empty cell.
--
--     due_date < CURRENT_DATE (not <=) means "the day has passed";
--     a task due today is not yet late.
-- ---------------------------------------------------------------------
SELECT t.id,
       t.title,
       t.status,
       t.due_date,
       CURRENT_DATE - t.due_date       AS days_overdue,
       coalesce(u.name, '(unassigned)') AS assignee
FROM   tasks t
LEFT   JOIN users u ON u.id = t.assignee_id
WHERE  t.due_date < CURRENT_DATE
  AND  t.status  <> 'done'
ORDER  BY t.due_date, t.id;


-- ---------------------------------------------------------------------
-- Q6. The top 3 users by number of 'done' tasks.
--
--     Filter, then aggregate, then rank - a leaderboard in one query.
--
--     Note WHERE, not HAVING: the filter is on individual task rows, so
--     it belongs before grouping. HAVING filters groups after the fact
--     and would be the wrong tool (and slower).
--
--     A user with 0 done tasks can never appear, because the INNER JOIN
--     plus WHERE status='done' removes them - which is the desired
--     behaviour for a leaderboard, and the opposite of Q3's requirement.
--     Same two tables, opposite join choice, both correct: that contrast
--     is the lesson.
--
--     KNOWN LIMITATION: LIMIT 3 breaks ties arbitrarily. This seed has
--     two users tied on 1 done task, so which one appears third is not
--     deterministic in principle. Q6b (challenge X1) fixes it properly.
-- ---------------------------------------------------------------------
SELECT u.id,
       u.name,
       count(t.id) AS done_tasks
FROM   users u
JOIN   tasks t ON t.assignee_id = u.id
WHERE  t.status = 'done'
GROUP  BY u.id, u.name
ORDER  BY done_tasks DESC, u.id
LIMIT  3;


-- ---------------------------------------------------------------------
-- Q7. The projects that have no tasks at all.
--
--     Finding an ABSENCE is a different skill from finding a presence.
--     NOT EXISTS is the clearest way to say it and the planner turns it
--     into an anti-join. Two alternatives and why they are worse:
--
--       LEFT JOIN tasks ... WHERE tasks.id IS NULL
--           Correct, and shown commented out below. Slightly indirect:
--           you join rows together in order to then discard the ones
--           that matched.
--
--       NOT IN (SELECT project_id FROM tasks)
--           A trap. If project_id were ever nullable and contained a
--           single NULL, NOT IN returns no rows at all, because
--           "x <> NULL" is unknown rather than true. NOT EXISTS is
--           immune to that. project_id is NOT NULL here, so it would
--           work today - but it is a habit that breaks silently.
-- ---------------------------------------------------------------------
SELECT p.id,
       p.name,
       u.name AS owner
FROM   projects p
JOIN   users u ON u.id = p.owner_id
WHERE  NOT EXISTS (
           SELECT 1
           FROM   tasks t
           WHERE  t.project_id = p.id
       )
ORDER  BY p.id;

-- Equivalent anti-join formulation, kept for comparison:
--   SELECT p.id, p.name
--   FROM   projects p
--   LEFT   JOIN tasks t ON t.project_id = p.id
--   WHERE  t.id IS NULL
--   ORDER  BY p.id;


-- ---------------------------------------------------------------------
-- Q8. The average number of tags per task.
--
--     THE TRAP: with an INNER JOIN to task_tags, tasks that have no tags
--     disappear from the denominator and the average comes out too high.
--     The correct denominator is every task, counting a task with no
--     tags as 0.
--
--     LEFT JOIN + count(tt.tag_id) gives 0 for those tasks; the outer
--     avg() then divides by all 15 tasks, not just the 13 that are
--     tagged. The check is arithmetic: the result must equal
--     total task_tags rows / total tasks.
--
--     The three extra columns make the difference auditable at a glance
--     rather than asking the reader to trust the number.
-- ---------------------------------------------------------------------
SELECT round(avg(per_task.tag_count), 4) AS avg_tags_per_task,
       count(*)                          AS tasks_counted,
       sum(per_task.tag_count)           AS total_task_tag_rows,
       count(*) FILTER (WHERE per_task.tag_count = 0) AS tasks_with_no_tags
FROM (
        SELECT t.id,
               count(tt.tag_id) AS tag_count   -- 0 when a task has no tags
        FROM   tasks t
        LEFT   JOIN task_tags tt ON tt.task_id = t.id
        GROUP  BY t.id
     ) AS per_task;

-- For contrast, the WRONG version - INNER JOIN drops untagged tasks and
-- inflates the average. Uncomment to see the two numbers differ:
--   SELECT round(avg(c.tag_count), 4) AS avg_tags_per_task_WRONG
--   FROM (SELECT t.id, count(*) AS tag_count
--         FROM tasks t JOIN task_tags tt ON tt.task_id = t.id
--         GROUP BY t.id) c;


-- ---------------------------------------------------------------------
-- Q9. The number of comments per task, highest first.
--
--     Same LEFT JOIN lesson as Q8, from the other direction: a task with
--     no comments must still be listed, showing 0. With an INNER JOIN
--     the quiet tasks vanish - and on a "which tasks need attention"
--     screen, a task nobody has commented on is often the interesting
--     one.
--
--     count(c.id) not count(*), for the same reason as Q3.
-- ---------------------------------------------------------------------
SELECT t.id,
       t.title,
       count(c.id) AS comment_count
FROM   tasks t
LEFT   JOIN comments c ON c.task_id = t.id
GROUP  BY t.id, t.title
ORDER  BY comment_count DESC, t.id;


-- ---------------------------------------------------------------------
-- Q10. Every project with its members and their roles.
--
--      This is the read Phase 4's role-based access control is built on:
--      "who may do what on this project". One row per membership.
--
--      LEFT JOIN from projects so a project with no members would still
--      appear (none in this seed, but the report should not hide one).
--      The join to users is INNER because project_members.user_id is
--      NOT NULL with an FK - a membership row cannot exist without a
--      user, so there is nothing to preserve.
--
--      Ordered by project, then by role in authority order rather than
--      alphabetically: owner, admin, member, viewer.
-- ---------------------------------------------------------------------
SELECT p.id      AS project_id,
       p.name    AS project,
       u.id      AS user_id,
       u.name    AS member,
       pm.role
FROM   projects p
LEFT   JOIN project_members pm ON pm.project_id = p.id
LEFT   JOIN users u            ON u.id = pm.user_id
ORDER  BY p.id,
          array_position(ARRAY['owner','admin','member','viewer'], pm.role),
          u.id;


-- =====================================================================
--  CHALLENGE - optional, extra marks
-- =====================================================================

-- ---------------------------------------------------------------------
-- Q6b. CHALLENGE X1. Q6 rewritten with a window function so that users
--      tied at third place are all kept.
--
--      WHY: LIMIT 3 chops the result set at a row boundary, and when two
--      users have the same done-count the one that survives depends on
--      whatever order the planner happened to produce. That is a result
--      which changes between runs on identical data - the worst kind of
--      bug, because it is invisible until it matters.
--
--      RANK() assigns the same rank to tied rows and then skips ranks
--      (1, 2, 3, 3, 5), so "rank <= 3" means "everyone in the top three
--      places" rather than "three rows". This seed has a deliberate tie
--      at third, so Q6b returns 4 rows where Q6 returns 3.
--
--      The rank has to be computed in a subquery: a window function is
--      evaluated after GROUP BY and cannot appear in WHERE.
--
--      DENSE_RANK() would also keep both tied users but would then give
--      rank 4 to the next user instead of 5. RANK() is the honest choice
--      for a leaderboard - if two people share third, nobody is fourth.
--      ROW_NUMBER() would reintroduce the exact bug we are fixing.
-- ---------------------------------------------------------------------
SELECT ranked.place,
       ranked.id,
       ranked.name,
       ranked.done_tasks
FROM (
        SELECT u.id,
               u.name,
               count(t.id)                              AS done_tasks,
               RANK() OVER (ORDER BY count(t.id) DESC)   AS place
        FROM   users u
        JOIN   tasks t ON t.assignee_id = u.id
        WHERE  t.status = 'done'
        GROUP  BY u.id, u.name
     ) AS ranked
WHERE  ranked.place <= 3
ORDER  BY ranked.place, ranked.id;


-- ---------------------------------------------------------------------
-- Q10b. CHALLENGE X2. Q10 rewritten so each role is its own column,
--       with exactly one row per project.
--
--       WHY: turning rows into columns is one of the most common
--       reporting requests, and plain GROUP BY cannot do it - GROUP BY
--       collapses rows downward, and this needs them spread sideways.
--
--       The aggregate FILTER clause is the SQL-standard way: each
--       count(*) FILTER (WHERE role = '...') counts only the rows
--       matching its own condition, all in one pass over the table.
--       count(*) FILTER returns 0 (not NULL) when nothing matches, which
--       is what a report wants.
--
--       LEFT JOIN again, so a project with no members shows 0 across the
--       board instead of disappearing.
--
--       The older idiom is sum(CASE WHEN role='owner' THEN 1 ELSE 0 END)
--       - identical result, more noise. FILTER has been available since
--       PostgreSQL 9.4 and reads far better. crosstab() from the tablefunc
--       extension is a third option, but it needs an extension and a
--       column list declared up front, which is worse for a fixed set of
--       four known roles.
-- ---------------------------------------------------------------------
SELECT p.id   AS project_id,
       p.name AS project,
       count(*) FILTER (WHERE pm.role = 'owner')  AS owners,
       count(*) FILTER (WHERE pm.role = 'admin')  AS admins,
       count(*) FILTER (WHERE pm.role = 'member') AS members,
       count(*) FILTER (WHERE pm.role = 'viewer') AS viewers,
       count(pm.user_id)                          AS total_members
FROM   projects p
LEFT   JOIN project_members pm ON pm.project_id = p.id
GROUP  BY p.id, p.name
ORDER  BY p.id;
