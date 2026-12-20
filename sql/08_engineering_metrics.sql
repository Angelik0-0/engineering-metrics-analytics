-- Calculate engineering metrics at the repository-month grain.

BEGIN;

-- PR creation cohort; review and outcome reflect the source snapshot.
CREATE OR REPLACE VIEW mart.pr_created_events AS
SELECT p.repository_id, p.pr_number, p.created_at,
       date_trunc('month', p.created_at AT TIME ZONE 'UTC')::date AS month,
       p.state, p.merged_at, v.pr_number IS NOT NULL AS review_record_present,
       v.num_review_events, v.num_reviewers
FROM core.pr_details p
LEFT JOIN core.pr_reviews v USING (repository_id, pr_number)
WHERE p.created_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
  AND p.created_at < TIMESTAMPTZ '2026-01-01 00:00:00+00';

-- Merge events; negative durations remain visible but are excluded from percentiles.
CREATE OR REPLACE VIEW mart.pr_merge_events AS
SELECT repository_id, pr_number, created_at, merged_at,
       date_trunc('month', merged_at AT TIME ZONE 'UTC')::date AS month,
       CASE WHEN merged_at >= created_at
            THEN EXTRACT(EPOCH FROM (merged_at - created_at)) / 3600.0
       END AS merge_hours
FROM core.pr_details
WHERE merged_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
  AND merged_at < TIMESTAMPTZ '2026-01-01 00:00:00+00';

-- Monthly repository grain; aggregate each event source before joining.
CREATE OR REPLACE VIEW mart.repository_month_metrics AS
WITH months AS (
    SELECT generate_series(TIMESTAMP '2024-01-01', TIMESTAMP '2025-12-01',
                           INTERVAL '1 month')::date AS month
), calendar AS (
    SELECT c.repository_id, m.month
    FROM core.repository_cohort c CROSS JOIN months m
), created AS (
    SELECT repository_id, month, COUNT(*) AS prs_created,
           COUNT(*) FILTER (WHERE merged_at IS NOT NULL) AS created_prs_merged_snapshot,
           COUNT(*) FILTER (WHERE review_record_present) AS review_records,
           COUNT(*) FILTER (WHERE num_review_events > 0) AS reviewed_prs,
           COUNT(*) FILTER (WHERE num_review_events = 0) AS zero_review_events_prs
    FROM mart.pr_created_events
    GROUP BY repository_id, month
), merged AS (
    SELECT repository_id, month, COUNT(*) AS prs_merged,
           COUNT(merge_hours) AS valid_merge_durations,
           COUNT(*) - COUNT(merge_hours) AS invalid_merge_durations,
           ROUND(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS median_merge_hours,
           ROUND(PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS p90_merge_hours
    FROM mart.pr_merge_events
    GROUP BY repository_id, month
), commits AS (
    SELECT repository_id, date_trunc('month', committer_date AT TIME ZONE 'UTC')::date AS month,
           COUNT(*) AS commits
    FROM core.commit_details
    WHERE committer_date >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND committer_date < TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY 1, 2
), ci AS (
    SELECT k.repository_id, date_trunc('month', k.committer_date AT TIME ZONE 'UTC')::date AS month,
           COUNT(*) AS ci_path_change_records,
           COUNT(DISTINCT k.commit_sha) AS unique_ci_commits
    FROM core.ci_commits k
    JOIN core.repository_cohort c USING (repository_id)
    WHERE k.committer_date >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND k.committer_date < TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY 1, 2
)
SELECT a.repository_id, a.month,
       COALESCE(p.prs_created, 0) AS prs_created,
       COALESCE(m.prs_merged, 0) AS prs_merged,
       COALESCE(k.commits, 0) AS commits,
       COALESCE(p.created_prs_merged_snapshot, 0) AS created_prs_merged_snapshot,
       COALESCE(p.review_records, 0) AS review_records,
       COALESCE(p.reviewed_prs, 0) AS reviewed_prs,
       COALESCE(p.zero_review_events_prs, 0) AS zero_review_events_prs,
       COALESCE(p.prs_created, 0) - COALESCE(p.review_records, 0) AS missing_review_records,
       ROUND(100.0 * p.review_records / NULLIF(p.prs_created, 0), 2) AS review_record_coverage_pct,
       ROUND(100.0 * p.reviewed_prs / NULLIF(p.review_records, 0), 2) AS recorded_review_pct,
       ROUND(100.0 * p.created_prs_merged_snapshot / NULLIF(p.prs_created, 0), 2) AS created_pr_merge_snapshot_pct,
       COALESCE(m.valid_merge_durations, 0) AS valid_merge_durations,
       COALESCE(m.invalid_merge_durations, 0) AS invalid_merge_durations,
       m.median_merge_hours, m.p90_merge_hours,
       COALESCE(ci.ci_path_change_records, 0) AS ci_path_change_records,
       COALESCE(ci.unique_ci_commits, 0) AS unique_ci_commits
FROM calendar a
LEFT JOIN created p USING (repository_id, month)
LEFT JOIN merged m USING (repository_id, month)
LEFT JOIN commits k USING (repository_id, month)
LEFT JOIN ci USING (repository_id, month);

COMMIT;

-- 1. DQ-014: invalid chronology and affected durations.
SELECT r.full_name, p.pr_number, p.created_at, p.closed_at, p.merged_at,
       p.closed_at < p.created_at AS invalid_close_date,
       p.merged_at < p.created_at AS invalid_merge_date,
       EXTRACT(EPOCH FROM (p.merged_at - p.created_at)) / 3600.0 AS raw_merge_hours
FROM core.pr_details p
JOIN core.repositories r ON r.id = p.repository_id
WHERE p.closed_at < p.created_at OR p.merged_at < p.created_at
ORDER BY r.full_name, p.pr_number;

-- 2. Monthly grain and control totals.
SELECT COUNT(*) AS repository_month_rows, COUNT(DISTINCT repository_id) AS repositories,
       COUNT(DISTINCT month) AS months,
       SUM(prs_created) AS prs_created, SUM(commits) AS commits,
       SUM(prs_merged) AS prs_merged,
       SUM(valid_merge_durations) AS valid_merge_durations,
       SUM(invalid_merge_durations) AS invalid_merge_durations,
       SUM(review_records) AS review_records, SUM(reviewed_prs) AS reviewed_prs,
       SUM(zero_review_events_prs) AS zero_review_events_prs,
       SUM(missing_review_records) AS missing_review_records
FROM mart.repository_month_metrics;

-- 3. Exact cohort-level duration statistics, not averages of repository percentiles.
SELECT COUNT(*) AS prs_merged, COUNT(merge_hours) AS valid_durations,
       COUNT(*) - COUNT(merge_hours) AS invalid_durations,
       ROUND(AVG(merge_hours), 2) AS avg_merge_hours,
       ROUND(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS median_merge_hours,
       ROUND(PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS p90_merge_hours
FROM mart.pr_merge_events;

-- 4. Monthly cohort activity and exact pooled duration percentiles.
WITH activity AS (
    SELECT month, SUM(prs_created) AS prs_created, SUM(prs_merged) AS prs_merged,
           SUM(commits) AS commits, SUM(review_records) AS review_records,
           SUM(reviewed_prs) AS reviewed_prs
    FROM mart.repository_month_metrics GROUP BY month
), durations AS (
    SELECT month, COUNT(merge_hours) AS valid_durations,
           ROUND(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS median_merge_hours,
           ROUND(PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS p90_merge_hours
    FROM mart.pr_merge_events GROUP BY month
)
SELECT a.month, a.prs_created, a.prs_merged, a.commits,
       ROUND(100.0 * a.reviewed_prs / NULLIF(a.review_records, 0), 2) AS recorded_review_pct,
       COALESCE(d.valid_durations, 0) AS valid_durations,
       d.median_merge_hours, d.p90_merge_hours
FROM activity a LEFT JOIN durations d USING (month)
ORDER BY a.month;

-- 5. Repository-level metrics over the full analysis period.
WITH activity AS (
    SELECT repository_id, SUM(prs_created) AS prs_created, SUM(prs_merged) AS prs_merged,
           SUM(commits) AS commits, SUM(review_records) AS review_records,
           SUM(reviewed_prs) AS reviewed_prs
    FROM mart.repository_month_metrics GROUP BY repository_id
), durations AS (
    SELECT repository_id, COUNT(merge_hours) AS valid_durations,
           ROUND(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS median_merge_hours,
           ROUND(PERCENTILE_CONT(0.9) WITHIN GROUP (ORDER BY merge_hours)::numeric, 2) AS p90_merge_hours
    FROM mart.pr_merge_events GROUP BY repository_id
)
SELECT r.full_name, c.band, a.prs_created, a.prs_merged, a.commits,
       ROUND(100.0 * a.reviewed_prs / NULLIF(a.review_records, 0), 2) AS recorded_review_pct,
       COALESCE(d.valid_durations, 0) AS valid_durations,
       d.median_merge_hours, d.p90_merge_hours
FROM activity a
JOIN core.repositories r ON r.id = a.repository_id
JOIN core.repository_cohort c ON c.repository_id = a.repository_id
LEFT JOIN durations d ON d.repository_id = a.repository_id
ORDER BY a.prs_created DESC, r.full_name;

-- 6. Grain, count partitions and duration consistency.
SELECT repository_id, month, COUNT(*) AS rows_per_key
FROM mart.repository_month_metrics GROUP BY repository_id, month
HAVING COUNT(*) <> 1;

SELECT * FROM mart.repository_month_metrics
WHERE review_records + missing_review_records <> prs_created
   OR reviewed_prs + zero_review_events_prs <> review_records
   OR valid_merge_durations + invalid_merge_durations <> prs_merged
   OR created_prs_merged_snapshot > prs_created
   OR median_merge_hours < 0 OR p90_merge_hours < median_merge_hours
   OR (valid_merge_durations = 0 AND (median_merge_hours IS NOT NULL OR p90_merge_hours IS NOT NULL))
   OR (valid_merge_durations > 0 AND (median_merge_hours IS NULL OR p90_merge_hours IS NULL));
