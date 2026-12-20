-- Detect and diagnose month-over-month deviations.

BEGIN;

-- Cohort-level monthly metrics with pooled merge-duration statistics.
CREATE OR REPLACE VIEW mart.cohort_month_metrics AS
WITH activity AS (
    SELECT month, SUM(prs_created) AS prs_created,
           SUM(prs_merged) AS prs_merged, SUM(commits) AS commits
    FROM mart.repository_month_metrics
    GROUP BY month
), durations AS (
    SELECT month, COUNT(merge_hours) AS valid_durations,
           ROUND(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS median_merge_hours,
           ROUND(PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS p90_merge_hours
    FROM mart.pr_merge_events
    GROUP BY month
)
SELECT a.*, COALESCE(d.valid_durations, 0) AS valid_durations,
       d.median_merge_hours, d.p90_merge_hours
FROM activity a
LEFT JOIN durations d USING (month);

-- Heuristic MoM flags; thresholds are project assumptions, not operational SLAs.
CREATE OR REPLACE VIEW mart.monthly_anomalies AS
WITH metric_values AS (
    SELECT m.month, v.metric, v.metric_value, v.min_delta, v.min_pct, v.min_sample,
           m.valid_durations
    FROM mart.cohort_month_metrics m
    CROSS JOIN LATERAL (VALUES
        ('prs_created', m.prs_created::numeric, 500::numeric, 20::numeric, 0),
        ('commits', m.commits::numeric, 300::numeric, 20::numeric, 0),
        ('p90_merge_hours', m.p90_merge_hours, 24::numeric, 50::numeric, 30)
    ) AS v(metric, metric_value, min_delta, min_pct, min_sample)
), history AS (
    SELECT *, LAG(month) OVER w AS previous_month,
           LAG(metric_value) OVER w AS previous_value,
           LAG(valid_durations) OVER w AS previous_valid_durations
    FROM metric_values
    WINDOW w AS (PARTITION BY metric ORDER BY month)
), changes AS (
    SELECT *, metric_value - previous_value AS delta,
           100.0 * (metric_value - previous_value) / NULLIF(previous_value, 0) AS change_pct
    FROM history
)
SELECT metric, month, previous_month, metric_value AS current_value, previous_value,
       delta, ROUND(change_pct, 2) AS change_pct,
       CASE WHEN delta > 0 THEN 'increase' ELSE 'decrease' END AS direction,
       min_delta, min_pct
FROM changes
WHERE previous_month = (month - INTERVAL '1 month')::date
  AND previous_value > 0
  AND ABS(delta) >= min_delta AND ABS(change_pct) >= min_pct
  AND (min_sample = 0 OR (valid_durations >= min_sample AND previous_valid_durations >= min_sample));

-- Additive decomposition of flagged activity changes.
CREATE OR REPLACE VIEW mart.anomaly_repository_contributions AS
WITH changes AS (
    SELECT a.metric, a.month, a.previous_month, a.delta AS cohort_delta,
           r.id AS repository_id, r.full_name,
           CASE a.metric WHEN 'prs_created' THEN curr.prs_created ELSE curr.commits END AS current_value,
           CASE a.metric WHEN 'prs_created' THEN prev.prs_created ELSE prev.commits END AS previous_value
    FROM mart.monthly_anomalies a
    JOIN mart.repository_month_metrics curr ON curr.month = a.month
    JOIN mart.repository_month_metrics prev ON prev.month = a.previous_month
        AND prev.repository_id = curr.repository_id
    JOIN core.repositories r ON r.id = curr.repository_id
    WHERE a.metric IN ('prs_created', 'commits')
), deltas AS (
    SELECT *, current_value - previous_value AS repository_delta
    FROM changes
)
SELECT *, ROUND(100.0 * repository_delta / NULLIF(cohort_delta, 0), 2) AS net_delta_share_pct,
       ROW_NUMBER() OVER (PARTITION BY metric, month ORDER BY ABS(repository_delta) DESC, repository_id) AS contribution_rank
FROM deltas;

-- Compare upper-tail composition using the same previous-month P90 cutoff.
CREATE OR REPLACE VIEW mart.anomaly_merge_tail AS
WITH counts AS (
    SELECT a.month, a.previous_month, a.previous_value AS cutoff_hours,
           a.current_value AS current_p90_hours,
           c.repository_id, r.full_name,
           COUNT(e.merge_hours) FILTER (WHERE e.month = a.previous_month) AS previous_valid,
           COUNT(e.merge_hours) FILTER (WHERE e.month = a.month) AS current_valid,
           COUNT(*) FILTER (WHERE e.month = a.previous_month AND e.merge_hours > a.previous_value) AS previous_tail,
           COUNT(*) FILTER (WHERE e.month = a.month AND e.merge_hours > a.previous_value) AS current_tail
    FROM mart.monthly_anomalies a
    CROSS JOIN core.repository_cohort c
    JOIN core.repositories r ON r.id = c.repository_id
    LEFT JOIN mart.pr_merge_events e ON e.repository_id = c.repository_id
        AND e.month IN (a.previous_month, a.month)
    WHERE a.metric = 'p90_merge_hours' AND a.direction = 'increase'
    GROUP BY a.month, a.previous_month, a.previous_value, a.current_value,
             c.repository_id, r.full_name
)
SELECT *, current_tail - previous_tail AS tail_count_delta,
       ROUND(100.0 * previous_tail / NULLIF(previous_valid, 0), 2) AS previous_tail_pct,
       ROUND(100.0 * current_tail / NULLIF(current_valid, 0), 2) AS current_tail_pct,
       ROW_NUMBER() OVER (PARTITION BY month ORDER BY current_tail - previous_tail DESC, repository_id) AS tail_rank
FROM counts;

COMMIT;

-- 1. Flagged cohort-level changes.
SELECT * FROM mart.monthly_anomalies ORDER BY month, metric;

-- 2. Largest repository contributions to additive changes.
SELECT * FROM mart.anomaly_repository_contributions
WHERE contribution_rank <= 5
ORDER BY month, metric, contribution_rank;

-- 3. Upper-tail composition for P90 increases.
SELECT * FROM mart.anomaly_merge_tail
WHERE tail_rank <= 10
ORDER BY month, tail_rank;

-- 4. PR-level evidence for the largest tail contributors.
WITH ranked AS (
    SELECT t.month, t.full_name, e.pr_number, e.created_at, e.merged_at,
           ROUND(e.merge_hours, 2) AS merge_hours, t.cutoff_hours,
           ROW_NUMBER() OVER (PARTITION BY t.month, t.repository_id ORDER BY e.merge_hours DESC, e.pr_number) AS sample_rank
    FROM mart.anomaly_merge_tail t
    JOIN mart.pr_merge_events e ON e.repository_id = t.repository_id AND e.month = t.month
    WHERE t.tail_rank <= 3 AND e.merge_hours > t.cutoff_hours
)
SELECT * FROM ranked WHERE sample_rank <= 5
ORDER BY month, full_name, sample_rank;

-- 5. Daily registered activity for the largest PR and commit decreases.
WITH ranked_cases AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY metric ORDER BY ABS(delta) DESC, month) AS case_rank
    FROM mart.monthly_anomalies
    WHERE metric IN ('prs_created', 'commits') AND direction = 'decrease'
), cases AS (
    SELECT a.metric, a.month, a.previous_month, c.repository_id, c.full_name
    FROM ranked_cases a
    JOIN mart.anomaly_repository_contributions c USING (metric, month)
    WHERE a.case_rank = 1 AND c.repository_delta < 0 AND c.contribution_rank <= 5
), days AS (
    SELECT c.*, d.day::date AS event_day
    FROM cases c
    CROSS JOIN LATERAL generate_series(c.previous_month::timestamp,
        c.month::timestamp + INTERVAL '1 month' - INTERVAL '1 day', INTERVAL '1 day') AS d(day)
), events AS (
    SELECT 'prs_created'::text AS metric, repository_id, (created_at AT TIME ZONE 'UTC')::date AS event_day
    FROM mart.pr_created_events
    UNION ALL
    SELECT 'commits', repository_id, (committer_date AT TIME ZONE 'UTC')::date
    FROM core.commit_details
    WHERE committer_date >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND committer_date < TIMESTAMPTZ '2026-01-01 00:00:00+00'
), daily AS (
    SELECT metric, repository_id, event_day, COUNT(*) AS events
    FROM events GROUP BY metric, repository_id, event_day
)
SELECT d.metric, d.month AS flagged_month, d.full_name, d.event_day,
       COALESCE(e.events, 0) AS registered_events
FROM days d LEFT JOIN daily e USING (metric, repository_id, event_day)
ORDER BY metric, full_name, event_day;

-- 6. Event keys for the largest decreasing repository in each flagged activity case.
WITH ranked_cases AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY metric ORDER BY ABS(delta) DESC, month) AS case_rank
    FROM mart.monthly_anomalies
    WHERE metric IN ('prs_created', 'commits') AND direction = 'decrease'
), contributors AS (
    SELECT c.*, ROW_NUMBER() OVER (PARTITION BY c.metric, c.month ORDER BY c.repository_delta, c.repository_id) AS repo_rank
    FROM mart.anomaly_repository_contributions c
    JOIN ranked_cases a USING (metric, month)
    WHERE a.case_rank = 1 AND c.repository_delta < 0
), events AS (
    SELECT c.metric, c.month AS flagged_month, c.full_name, p.month AS event_month,
           p.pr_number::text AS event_key, p.created_at AS event_at
    FROM contributors c JOIN mart.pr_created_events p ON p.repository_id = c.repository_id
       AND p.month IN (c.month, c.previous_month)
    WHERE c.repo_rank = 1 AND c.metric = 'prs_created'
    UNION ALL
    SELECT c.metric, c.month, c.full_name, date_trunc('month', k.committer_date AT TIME ZONE 'UTC')::date,
           k.commit_sha, k.committer_date
    FROM contributors c JOIN core.commit_details k ON k.repository_id = c.repository_id
       AND k.committer_date >= (c.previous_month::timestamp AT TIME ZONE 'UTC')
       AND k.committer_date < ((c.month::timestamp + INTERVAL '1 month') AT TIME ZONE 'UTC')
    WHERE c.repo_rank = 1 AND c.metric = 'commits'
), ranked AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY metric, flagged_month, event_month ORDER BY event_at, event_key) AS sample_rank
    FROM events
)
SELECT * FROM ranked WHERE sample_rank <= 10
ORDER BY metric, flagged_month, event_month, sample_rank;

-- 7. Additive reconciliation; zero rows expected.
SELECT metric, month, MAX(cohort_delta) AS cohort_delta,
       SUM(repository_delta) AS reconstructed_delta, COUNT(*) AS repository_count
FROM mart.anomaly_repository_contributions
GROUP BY metric, month
HAVING SUM(repository_delta) IS DISTINCT FROM MAX(cohort_delta)
    OR COUNT(*) <> (SELECT COUNT(*) FROM core.repository_cohort);

-- 8. Snapshot boundaries; maximum event date does not prove complete coverage.
SELECT 'pr_created' AS event_type, MIN(created_at) AS min_event_at, MAX(created_at) AS max_event_at FROM core.pr_details
UNION ALL SELECT 'pr_merged', MIN(merged_at), MAX(merged_at) FROM core.pr_details
UNION ALL SELECT 'commits', MIN(committer_date), MAX(committer_date) FROM core.commit_details;
