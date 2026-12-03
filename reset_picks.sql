-- Clear ALL picks so the exchange starts fresh. Keeps the people, rules and functions.
-- Run in the Supabase SQL editor (sansayaw project). Cannot be undone.

-- 1. Preview what will be deleted:
SELECT giver, drawn_at FROM setlog_santa.draws ORDER BY drawn_at;

-- 2. Delete:
DELETE FROM setlog_santa.draws;

-- 3. Verify (expect 0):
SELECT count(*) FROM setlog_santa.draws;
