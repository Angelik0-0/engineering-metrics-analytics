-- Build repository references and BI dimensions and detail views.

BEGIN;

-- Repository aliases observed in the source snapshot.
CREATE TABLE core.repository_aliases (
    alias_name TEXT PRIMARY KEY,
    repository_id BIGINT NOT NULL REFERENCES core.repositories(id),
    alias_type TEXT NOT NULL CHECK (alias_type IN ('source_name', 'resolved_name'))
);

CREATE UNIQUE INDEX idx_repository_aliases_normalized
ON core.repository_aliases (lower(alias_name));

INSERT INTO core.repository_aliases (alias_name, repository_id, alias_type)
SELECT full_name, id, 'source_name'
FROM core.repositories
UNION ALL
SELECT m.repo_resolved_name, r.id, 'resolved_name'
FROM core.repo_metrics m
JOIN core.repositories r ON r.id = m.repository_id
WHERE NULLIF(m.repo_resolved_name, '') IS NOT NULL
  AND lower(m.repo_resolved_name) <> lower(r.full_name);

-- Reference coverage and alias resolution checks.
CREATE OR REPLACE VIEW dq.mapping_check_results AS
WITH checks (check_id, check_name, checked_rows, affected_rows) AS (
    SELECT 'DQ-017', 'Source name not resolved to its repository ID', COUNT(*),
           COUNT(*) FILTER (WHERE a.repository_id IS DISTINCT FROM r.id)
    FROM core.repositories r
    LEFT JOIN core.repository_aliases a ON lower(a.alias_name) = lower(r.full_name)
    UNION ALL
    SELECT 'DQ-018', 'Resolved name not mapped to its repository ID', COUNT(*),
           COUNT(*) FILTER (WHERE a.repository_id IS DISTINCT FROM m.repository_id)
    FROM core.repo_metrics m
    LEFT JOIN core.repository_aliases a ON lower(a.alias_name) = lower(m.repo_resolved_name)
    WHERE NULLIF(m.repo_resolved_name, '') IS NOT NULL
)
SELECT check_id, check_name, checked_rows, affected_rows,
       ROUND(100.0 * affected_rows / NULLIF(checked_rows, 0), 2) AS affected_pct,
       CASE WHEN checked_rows = 0 THEN 'NOT_EVALUATED'
            WHEN affected_rows = 0 THEN 'PASS' ELSE 'FAIL' END AS status
FROM checks;

CREATE OR REPLACE VIEW dq.all_check_results AS
SELECT * FROM dq.check_results
UNION ALL
SELECT * FROM dq.mapping_check_results;

-- Repository dimension; resolved owner is a GitHub account, not a development team.
CREATE OR REPLACE VIEW mart.dim_repository AS
SELECT r.id AS repository_id, r.full_name, m.repo_resolved_name,
       split_part(COALESCE(NULLIF(m.repo_resolved_name, ''), r.full_name), '/', 1) AS owner_name,
       COALESCE(r.language, 'Unknown') AS language,
       r.owner_type, r.archived, r.disabled,
       c.repository_id IS NOT NULL AS in_cohort, c.band, c.selection_reason
FROM core.repositories r
LEFT JOIN core.repo_metrics m ON m.repository_id = r.id
LEFT JOIN core.repository_cohort c ON c.repository_id = r.id;

-- Shared monthly calendar for event and aggregate facts.
CREATE OR REPLACE VIEW mart.dim_month AS
SELECT d::date AS month,
       EXTRACT(YEAR FROM d)::INTEGER AS year,
       EXTRACT(MONTH FROM d)::INTEGER AS month_number,
       EXTRACT(QUARTER FROM d)::INTEGER AS quarter_number,
       TO_CHAR(d, 'YYYY-MM') AS month_label
FROM generate_series(TIMESTAMP '2024-01-01', TIMESTAMP '2025-12-01', INTERVAL '1 month') AS g(d);

-- Event drill-down for the five largest absolute contributions per activity flag.
CREATE OR REPLACE VIEW mart.anomaly_activity_events AS
SELECT a.metric, a.month AS flagged_month, p.month AS event_month,
       a.repository_id, a.contribution_rank, p.pr_number::text AS event_key,
       p.created_at AS event_at
FROM mart.anomaly_repository_contributions a
JOIN mart.pr_created_events p ON p.repository_id = a.repository_id
    AND p.month IN (a.previous_month, a.month)
WHERE a.metric = 'prs_created' AND a.contribution_rank <= 5
UNION ALL
SELECT a.metric, a.month, date_trunc('month', k.committer_date AT TIME ZONE 'UTC')::date,
       a.repository_id, a.contribution_rank, k.commit_sha, k.committer_date
FROM mart.anomaly_repository_contributions a
JOIN core.commit_details k ON k.repository_id = a.repository_id
    AND k.committer_date >= (a.previous_month::timestamp AT TIME ZONE 'UTC')
    AND k.committer_date < ((a.month::timestamp + INTERVAL '1 month') AT TIME ZONE 'UTC')
WHERE a.metric = 'commits' AND a.contribution_rank <= 5;

-- PR evidence above the previous cohort P90 for the three leading tail contributors.
CREATE OR REPLACE VIEW mart.anomaly_pr_evidence AS
SELECT t.month AS flagged_month, t.repository_id, e.pr_number,
       e.created_at, e.merged_at, e.merge_hours, t.cutoff_hours, t.tail_rank
FROM mart.anomaly_merge_tail t
JOIN mart.pr_merge_events e ON e.repository_id = t.repository_id AND e.month = t.month
WHERE t.tail_rank <= 3 AND e.merge_hours > t.cutoff_hours;

COMMIT;

-- 1. Reference cardinalities.
SELECT 'repository_aliases' AS object_name, COUNT(*) AS actual_rows, 1953 AS expected_rows FROM core.repository_aliases
UNION ALL SELECT 'dim_repository', COUNT(*), 1952 FROM mart.dim_repository
UNION ALL SELECT 'dim_month', COUNT(*), 24 FROM mart.dim_month;

-- 2. Repository and owner coverage.
SELECT COUNT(*) AS repositories,
       COUNT(DISTINCT repository_id) AS unique_repository_ids,
       COUNT(DISTINCT owner_name) AS owners,
       COUNT(*) FILTER (WHERE in_cohort) AS cohort_repositories,
       COUNT(DISTINCT owner_name) FILTER (WHERE in_cohort) AS cohort_owners
FROM mart.dim_repository;

-- 3. Source and resolved names for observed aliases.
SELECT a.repository_id, a.alias_name, a.alias_type, r.full_name
FROM core.repository_aliases a
JOIN core.repositories r ON r.id = a.repository_id
WHERE EXISTS (
    SELECT 1 FROM core.repository_aliases b
    WHERE b.repository_id = a.repository_id AND b.alias_type = 'resolved_name'
)
ORDER BY a.repository_id, a.alias_type;

-- 4. Reference checks.
SELECT * FROM dq.mapping_check_results ORDER BY check_id;

-- 5. Dimension join reconciliation.
SELECT COUNT(*) AS monthly_rows, COUNT(DISTINCT f.repository_id) AS repositories,
       COUNT(DISTINCT f.month) AS months,
       SUM(f.prs_created) AS prs_created, SUM(f.prs_merged) AS prs_merged,
       SUM(f.commits) AS commits
FROM mart.repository_month_metrics f
JOIN mart.dim_repository r USING (repository_id)
JOIN mart.dim_month m USING (month);

-- 6. Activity evidence counts vs flagged contributions; zero rows expected.
WITH evidence AS (
    SELECT metric, flagged_month, repository_id,
           COUNT(*) FILTER (WHERE event_month = flagged_month) AS current_count,
           COUNT(*) FILTER (WHERE event_month < flagged_month) AS previous_count
    FROM mart.anomaly_activity_events
    GROUP BY metric, flagged_month, repository_id
)
SELECT a.metric, a.month, a.repository_id, a.current_value, a.previous_value,
       COALESCE(e.current_count, 0) AS current_count,
       COALESCE(e.previous_count, 0) AS previous_count
FROM mart.anomaly_repository_contributions a
LEFT JOIN evidence e ON e.metric = a.metric AND e.flagged_month = a.month
    AND e.repository_id = a.repository_id
WHERE a.contribution_rank <= 5
  AND (a.current_value <> COALESCE(e.current_count, 0)
       OR a.previous_value <> COALESCE(e.previous_count, 0));

-- 7. Upper-tail evidence counts vs the corresponding tail aggregates; zero rows expected.
WITH evidence AS (
    SELECT flagged_month, repository_id, COUNT(*) AS pr_count
    FROM mart.anomaly_pr_evidence GROUP BY flagged_month, repository_id
)
SELECT t.month, t.repository_id, t.current_tail, COALESCE(e.pr_count, 0) AS evidence_count
FROM mart.anomaly_merge_tail t
LEFT JOIN evidence e ON e.flagged_month = t.month AND e.repository_id = t.repository_id
WHERE t.tail_rank <= 3 AND t.current_tail <> COALESCE(e.pr_count, 0);

-- 8. Combined quality register status distribution.
SELECT status, COUNT(*) AS checks FROM dq.all_check_results GROUP BY status ORDER BY status;
