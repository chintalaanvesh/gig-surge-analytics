-- =============================================================================
-- Gig Surge Analytics — PostgreSQL Setup
-- =============================================================================
-- Run this on a fresh PostgreSQL database before importing the n8n workflows.
-- Compatible with PostgreSQL 13+.
-- =============================================================================


-- -----------------------------------------------------------------------------
-- TABLE: surge_data
-- Primary store for all extracted surge incentive records.
-- One row per surge slot: unique on (store, start_date, start_time).
-- -----------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS surge_data (
  -- Store identifier extracted from the screenshot filename (e.g. "ES180", "ES12")
  store             TEXT            NOT NULL,

  -- Surge window start (stored as text to preserve original format: "17 Mar 2026")
  start_date        TEXT            NOT NULL,
  start_time        TEXT            NOT NULL,   -- e.g. "10:00 am"

  -- Surge window end
  end_date          TEXT,
  end_time          TEXT,

  -- Derived time dimensions
  day               TEXT,   -- Monday, Tuesday, ..., Sunday
  time_of_day       TEXT,   -- Morning, Afternoon, Evening, Night

  -- Surge classification
  surge_type        TEXT,   -- 'milestone' or 'per_order'

  -- Milestone tiers: rider must earn Rs. targetN in a day to unlock incentiveN bonus
  -- NULL for per_order rows
  target1           INTEGER,
  target2           INTEGER,
  target3           INTEGER,
  target4           INTEGER,
  target5           INTEGER,
  target6           INTEGER,

  incentive1        INTEGER,
  incentive2        INTEGER,
  incentive3        INTEGER,
  incentive4        INTEGER,
  incentive5        INTEGER,
  incentive6        INTEGER,

  -- Per-order bonus: extra Rs. earned per delivery (NULL for milestone rows)
  bonus_per_order   INTEGER,

  -- Audit timestamp (set on insert, updated on upsert)
  synced_at         TIMESTAMPTZ     NOT NULL DEFAULT NOW(),

  PRIMARY KEY (store, start_date, start_time)
);

COMMENT ON TABLE surge_data IS
  'Raw surge incentive data extracted from delivery platform screenshots via GPT-4o OCR.';

COMMENT ON COLUMN surge_data.target1 IS
  'Rupee earning threshold for milestone tier 1. Rider must earn this much in a day to unlock incentive1.';
COMMENT ON COLUMN surge_data.incentive1 IS
  'Bonus rupees paid when rider hits target1. Only the highest tier hit pays out (not cumulative).';
COMMENT ON COLUMN surge_data.bonus_per_order IS
  'Extra rupees added per order for per_order surge type. NULL for milestone rows.';


-- -----------------------------------------------------------------------------
-- VIEW: surge_analytics
-- Pre-aggregated metrics per (store, surge_type) for fast AI agent queries.
-- IMPORTANT: Never add GROUP BY when querying this view — it returns one row
-- per (store, surge_type) and computed columns are already scalar values.
-- -----------------------------------------------------------------------------

CREATE OR REPLACE VIEW surge_analytics AS
SELECT
  store,
  start_date,
  start_time,
  end_date,
  end_time,
  day,
  time_of_day,
  surge_type,

  target1, target2, target3, target4, target5, target6,
  incentive1, incentive2, incentive3, incentive4, incentive5, incentive6,
  bonus_per_order,

  synced_at,

  -- Derived: highest achievable milestone bonus (best incentive tier available)
  GREATEST(
    incentive1, incentive2, incentive3,
    incentive4, incentive5, incentive6
  ) AS max_incentive,

  -- Derived: average milestone bonus across available tiers
  ROUND(
    (
      COALESCE(incentive1, 0) + COALESCE(incentive2, 0) + COALESCE(incentive3, 0) +
      COALESCE(incentive4, 0) + COALESCE(incentive5, 0) + COALESCE(incentive6, 0)
    )::NUMERIC /
    NULLIF(
      (CASE WHEN incentive1 IS NOT NULL THEN 1 ELSE 0 END +
       CASE WHEN incentive2 IS NOT NULL THEN 1 ELSE 0 END +
       CASE WHEN incentive3 IS NOT NULL THEN 1 ELSE 0 END +
       CASE WHEN incentive4 IS NOT NULL THEN 1 ELSE 0 END +
       CASE WHEN incentive5 IS NOT NULL THEN 1 ELSE 0 END +
       CASE WHEN incentive6 IS NOT NULL THEN 1 ELSE 0 END),
      0
    ), 2
  ) AS avg_incentive,

  -- Derived: total earnings at top milestone tier (target6 + incentive6)
  COALESCE(target6, 0) + COALESCE(incentive6, 0) AS max_potential_earning,

  -- Alias for per_order bonus (for consistent column naming across surge types)
  bonus_per_order AS effective_bonus

FROM surge_data;

COMMENT ON VIEW surge_analytics IS
  'Pre-aggregated surge metrics. One row per surge slot. '
  'Do NOT use GROUP BY — columns like max_incentive are already scalar per row.';


-- -----------------------------------------------------------------------------
-- INDEXES
-- -----------------------------------------------------------------------------

CREATE INDEX IF NOT EXISTS idx_surge_store
  ON surge_data (store);

CREATE INDEX IF NOT EXISTS idx_surge_day
  ON surge_data (day);

CREATE INDEX IF NOT EXISTS idx_surge_type
  ON surge_data (surge_type);

CREATE INDEX IF NOT EXISTS idx_surge_time_of_day
  ON surge_data (time_of_day);

CREATE INDEX IF NOT EXISTS idx_surge_synced_at
  ON surge_data (synced_at DESC);
