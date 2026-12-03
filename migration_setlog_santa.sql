-- Setlog Santa: gift-exchange name draw, in its own schema on the sansayaw project.
-- Run once in the Supabase SQL editor.
-- Then add "setlog_santa" to: Supabase Dashboard → Settings → API → Exposed schemas.
--
-- Undo: DROP SCHEMA setlog_santa CASCADE;  (also remove it from Exposed schemas)

CREATE SCHEMA IF NOT EXISTS setlog_santa;

-- ── People in the exchange ────────────────────────────────────────────
CREATE TABLE setlog_santa.people (
  name text PRIMARY KEY
);
INSERT INTO setlog_santa.people (name)
VALUES ('Ariane'), ('Ello'), ('Gelo'), ('Nikko'), ('Serville');

-- ── Draws made so far ─────────────────────────────────────────────────
-- giver is the PK      → each person draws once
-- recipient is UNIQUE  → each person is drawn once
CREATE TABLE setlog_santa.draws (
  giver     text PRIMARY KEY REFERENCES setlog_santa.people(name),
  recipient text NOT NULL UNIQUE REFERENCES setlog_santa.people(name),
  drawn_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (giver <> recipient)
);

-- ── Every complete assignment that obeys the rules ────────────────────
-- With 5 people there are only 44 no-self-gift assignments, so we list
-- them all up front. A name is offered only if it still appears that still appears
-- in at least one valid assignment matching every pick so far", which
-- guarantees nobody who picks later ever gets stuck.
CREATE TABLE setlog_santa.valid_assignments (
  assignment_id int  NOT NULL,
  giver         text NOT NULL,
  recipient     text NOT NULL,
  PRIMARY KEY (assignment_id, giver)
);

WITH n AS (SELECT name FROM setlog_santa.people),
perms AS (
  -- one column per giver, holding the person they give to
  SELECT a.name AS ariane, e.name AS ello, g.name AS gelo, k.name AS nikko, s.name AS serville
  FROM n a, n e, n g, n k, n s
  WHERE (SELECT count(DISTINCT x) FROM unnest(ARRAY[a.name, e.name, g.name, k.name, s.name]) x) = 5
    AND a.name <> 'Ariane' AND e.name <> 'Ello' AND g.name <> 'Gelo'
    AND k.name <> 'Nikko'  AND s.name <> 'Serville'
),
valid AS (
  SELECT row_number() OVER () AS id, p.*
  FROM perms p
  WHERE
    -- Rule 1: Ariane and Nikko don't draw each other
    NOT (p.ariane = 'Nikko' AND p.nikko = 'Ariane')
    -- Rule 2: Gelo, Ello and Serville don't all three give within their trio
    AND NOT (
          p.gelo     IN ('Ello', 'Serville')
      AND p.ello     IN ('Gelo', 'Serville')
      AND p.serville IN ('Gelo', 'Ello')
    )
)
INSERT INTO setlog_santa.valid_assignments (assignment_id, giver, recipient)
SELECT v.id, pair.giver, pair.recipient
FROM valid v
CROSS JOIN LATERAL (VALUES
  ('Ariane',   v.ariane),
  ('Ello',     v.ello),
  ('Gelo',     v.gelo),
  ('Nikko',    v.nikko),
  ('Serville', v.serville)
) AS pair(giver, recipient);

-- ── Lock the tables down; the page only talks to the functions below ──
ALTER TABLE setlog_santa.people            ENABLE ROW LEVEL SECURITY;
ALTER TABLE setlog_santa.draws             ENABLE ROW LEVEL SECURITY;
ALTER TABLE setlog_santa.valid_assignments ENABLE ROW LEVEL SECURITY;
-- (no policies on purpose: anon cannot read or write the tables directly,
--  so nobody can peek at who drew whom from the browser console)

-- Who has drawn already (but not who they drew).
CREATE OR REPLACE FUNCTION setlog_santa.status()
RETURNS TABLE (name text, has_drawn boolean)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = setlog_santa, pg_temp
AS $$
  SELECT p.name, d.giver IS NOT NULL
  FROM people p
  LEFT JOIN draws d ON d.giver = p.name
  ORDER BY p.name;
$$;

-- Names p_giver may pick right now: not taken, not themselves, and not a
-- pick that would leave someone later with no valid name. Empty once they
-- have picked.
CREATE OR REPLACE FUNCTION setlog_santa.options(p_giver text)
RETURNS TABLE (name text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = setlog_santa, pg_temp
AS $$
  SELECT DISTINCT va.recipient
  FROM valid_assignments va
  WHERE va.giver = p_giver
    AND NOT EXISTS (SELECT 1 FROM draws WHERE giver = p_giver)
    -- this assignment agrees with every pick made so far
    AND NOT EXISTS (
      SELECT 1 FROM draws d
      WHERE NOT EXISTS (
        SELECT 1 FROM valid_assignments x
        WHERE x.assignment_id = va.assignment_id
          AND x.giver = d.giver
          AND x.recipient = d.recipient
      )
    )
  ORDER BY 1;
$$;

-- Record p_giver's pick. Re-checks against options() under a lock, so a
-- name taken a second ago (or now against the rules) is refused.
CREATE OR REPLACE FUNCTION setlog_santa.choose(p_giver text, p_recipient text)
RETURNS text
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = setlog_santa, pg_temp
AS $$
BEGIN
  -- One pick at a time: two picks in the same second could each be fine
  -- alone but leave a dead end together.
  LOCK TABLE draws IN EXCLUSIVE MODE;

  IF NOT EXISTS (SELECT 1 FROM people WHERE name = p_giver) THEN
    RAISE EXCEPTION 'Unknown name: %', p_giver;
  END IF;

  IF EXISTS (SELECT 1 FROM draws WHERE giver = p_giver) THEN
    RAISE EXCEPTION '% has already picked someone', p_giver;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM options(p_giver) o WHERE o.name = p_recipient) THEN
    RAISE EXCEPTION 'Sorry, % is no longer available. Please pick again.', p_recipient;
  END IF;

  INSERT INTO draws (giver, recipient) VALUES (p_giver, p_recipient);
  RETURN p_recipient;
END;
$$;

-- Who p_giver picked (NULL if they haven't yet).
CREATE OR REPLACE FUNCTION setlog_santa.my_pick(p_giver text)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = setlog_santa, pg_temp
AS $$
  SELECT recipient FROM draws WHERE giver = p_giver;
$$;

GRANT USAGE ON SCHEMA setlog_santa TO anon, authenticated;
REVOKE EXECUTE ON FUNCTION setlog_santa.status()             FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION setlog_santa.options(text)        FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION setlog_santa.choose(text, text)   FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION setlog_santa.my_pick(text)        FROM PUBLIC;
GRANT  EXECUTE ON FUNCTION setlog_santa.status()             TO anon, authenticated;
GRANT  EXECUTE ON FUNCTION setlog_santa.options(text)        TO anon, authenticated;
GRANT  EXECUTE ON FUNCTION setlog_santa.choose(text, text)   TO anon, authenticated;
GRANT  EXECUTE ON FUNCTION setlog_santa.my_pick(text)        TO anon, authenticated;

NOTIFY pgrst, 'reload schema';

-- ── Verify ────────────────────────────────────────────────────────────
-- SELECT count(DISTINCT assignment_id) FROM setlog_santa.valid_assignments;
--   → 42 (44 no-self assignments, minus the 2 where Ariane↔Nikko swap,
--         which are the same 2 where Gelo/Ello/Serville form a closed loop)
-- SELECT * FROM setlog_santa.status();   → 5 rows, all has_drawn = false
