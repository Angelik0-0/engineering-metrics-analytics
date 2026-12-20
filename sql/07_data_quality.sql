-- Build the base data quality register and reconciliations.

BEGIN;

-- Historical source reconciliation; detailed coverage is limited to the cohort.
CREATE OR REPLACE VIEW dq.repository_reconciliation AS
WITH reviews AS (
    SELECT repository_id, COUNT(*) AS review_rows
    FROM core.pr_reviews GROUP BY repository_id
), prs AS (
    SELECT repository_id, COUNT(*) AS detail_prs
    FROM core.pr_details GROUP BY repository_id
), commits AS (
    SELECT repository_id, COUNT(*) AS detail_commits
    FROM core.commit_details GROUP BY repository_id
)
SELECT r.id AS repository_id, r.full_name, r.language, c.band,
       c.repository_id IS NOT NULL AS in_cohort,
       m.pull_requests AS reported_prs,
       COALESCE(v.review_rows, 0) AS review_rows,
       COALESCE(v.review_rows, 0) - m.pull_requests AS review_gap,
       CASE WHEN c.repository_id IS NOT NULL THEN COALESCE(p.detail_prs, 0) END AS detail_prs,
       CASE WHEN c.repository_id IS NOT NULL THEN COALESCE(p.detail_prs, 0) - m.pull_requests END AS detail_pr_gap,
       m.commits AS reported_commits,
       CASE WHEN c.repository_id IS NOT NULL THEN COALESCE(k.detail_commits, 0) END AS detail_commits,
       CASE WHEN c.repository_id IS NOT NULL THEN COALESCE(k.detail_commits, 0) - m.commits END AS commit_gap
FROM core.repositories r
JOIN core.repo_metrics m ON m.repository_id = r.id
LEFT JOIN core.repository_cohort c ON c.repository_id = r.id
LEFT JOIN reviews v ON v.repository_id = r.id
LEFT JOIN prs p ON p.repository_id = r.id
LEFT JOIN commits k ON k.repository_id = r.id;

-- PR keys present in only one detailed source, restricted to the cohort.
CREATE OR REPLACE VIEW dq.pr_key_gaps AS
WITH cohort_reviews AS (
    SELECT v.repository_id, v.pr_number
    FROM core.pr_reviews v
    JOIN core.repository_cohort c USING (repository_id)
)
SELECT COALESCE(p.repository_id, v.repository_id) AS repository_id,
       COALESCE(p.pr_number, v.pr_number) AS pr_number,
       CASE WHEN p.pr_number IS NULL THEN 'review_only' ELSE 'detail_only' END AS gap_type,
       p.created_at
FROM core.pr_details p
FULL JOIN cohort_reviews v USING (repository_id, pr_number)
WHERE p.pr_number IS NULL OR v.pr_number IS NULL;

-- CI configuration aggregates reconciled against path-level records.
CREATE OR REPLACE VIEW dq.ci_path_reconciliation AS
WITH detail AS (
    SELECT repository_id, configuration_file, COUNT(*) AS actual_count
    FROM core.ci_commits
    GROUP BY repository_id, configuration_file
)
SELECT COALESCE(a.repository_id, d.repository_id) AS repository_id,
       COALESCE(a.configuration_file, d.configuration_file) AS configuration_file,
       a.commit_count AS reported_count, d.actual_count
FROM core.ci_configuration_counts a
FULL JOIN detail d USING (repository_id, configuration_file);

-- Review interaction aggregates use event counts, not PR counts.
CREATE OR REPLACE VIEW dq.review_interaction_reconciliation AS
WITH events AS (
    SELECT repository_id, SUM(num_review_events) AS review_events,
           SUM(num_review_events) FILTER (WHERE num_reviewers >= 2) AS discussion_events
    FROM core.pr_reviews GROUP BY repository_id
)
SELECT i.repository_id, i.review_prs AS reported_review_events,
       COALESCE(e.review_events, 0) AS actual_review_events,
       i.discussion_prs AS reported_discussion_events,
       COALESCE(e.discussion_events, 0) AS actual_discussion_events
FROM core.repo_interactions i
LEFT JOIN events e USING (repository_id);

-- Snapshot checks: warnings require investigation; limitations are not defects.
CREATE OR REPLACE VIEW dq.check_results AS
WITH checks AS (
    SELECT 'DQ-001' AS check_id, 'Reported PR count vs review rows (all repositories)' AS check_name,
           'WARN' AS on_nonzero, COUNT(*) AS checked_rows,
           COUNT(*) FILTER (WHERE review_gap <> 0) AS affected_rows
    FROM dq.repository_reconciliation
    UNION ALL
    SELECT 'DQ-001A', 'Reported PR count vs PR details (cohort)', 'WARN', COUNT(*),
           COUNT(*) FILTER (WHERE detail_pr_gap <> 0)
    FROM dq.repository_reconciliation WHERE in_cohort
    UNION ALL
    SELECT 'DQ-001B', 'PR keys missing in review source (cohort)', 'WARN', COUNT(*),
           COUNT(*) FILTER (WHERE v.pr_number IS NULL)
    FROM core.pr_details p
    LEFT JOIN core.pr_reviews v USING (repository_id, pr_number)
    UNION ALL
    SELECT 'DQ-001C', 'Review keys missing in PR details (cohort)', 'WARN', COUNT(*),
           COUNT(*) FILTER (WHERE p.pr_number IS NULL)
    FROM core.pr_reviews v JOIN core.repository_cohort c USING (repository_id)
    LEFT JOIN core.pr_details p USING (repository_id, pr_number)
    UNION ALL
    SELECT 'DQ-002', 'Invalid CI commit SHA after schema correction', 'FAIL', COUNT(*),
           COUNT(*) FILTER (WHERE commit_sha IS NULL OR commit_sha !~ '^[0-9a-f]{40}$')
    FROM raw.ci_commits
    UNION ALL
    SELECT 'DQ-003', 'CI path aggregates vs path detail', 'FAIL', COUNT(*),
           COUNT(*) FILTER (WHERE reported_count IS DISTINCT FROM actual_count)
    FROM dq.ci_path_reconciliation
    UNION ALL
    SELECT 'DQ-004', 'Detected GitHub Actions with zero recorded runs', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE g.gha_run_count = 0)
    FROM core.ci_services s JOIN core.gha_runs g USING (repository_id)
    WHERE s.service_name = 'GitHub Actions'
    UNION ALL
    SELECT 'DQ-005', 'Review and discussion event aggregate mismatch', 'FAIL', COUNT(*),
           COUNT(*) FILTER (WHERE reported_review_events IS DISTINCT FROM actual_review_events
                             OR reported_discussion_events IS DISTINCT FROM actual_discussion_events)
    FROM dq.review_interaction_reconciliation
    UNION ALL
    SELECT 'DQ-006', 'Missing Travis CI build count', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE travis_build_count IS NULL)
    FROM core.gha_runs
    UNION ALL
    SELECT 'DQ-007', 'Repository resolved name differs from source name', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE m.repo_resolved_name IS DISTINCT FROM r.full_name)
    FROM core.repo_metrics m JOIN core.repositories r ON r.id = m.repository_id
    UNION ALL
    SELECT 'DQ-008', 'Both issue discussion metrics are zero', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE review_issues = 0 AND discussion_issues = 0)
    FROM core.repo_interactions
    UNION ALL
    SELECT 'DQ-009A', 'PR review events at source collection cap (100)', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE num_review_events >= 100)
    FROM core.pr_reviews
    UNION ALL
    SELECT 'DQ-009B', 'CI path commit counts at collection cap (1000)', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE commit_count >= 1000)
    FROM core.ci_configuration_counts
    UNION ALL
    SELECT 'DQ-010', 'GitHub Actions run counts at observed maximum (40000)', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE gha_run_count = 40000)
    FROM core.gha_runs
    UNION ALL
    SELECT 'DQ-011', 'Merged PRs without merge commit SHA', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE merge_commit_sha IS NULL)
    FROM core.pr_details WHERE merged_at IS NOT NULL
    UNION ALL
    SELECT 'DQ-012', 'Reported commit count vs commit details (cohort)', 'WARN', COUNT(*),
           COUNT(*) FILTER (WHERE commit_gap <> 0)
    FROM dq.repository_reconciliation WHERE in_cohort
    UNION ALL
    SELECT 'DQ-013A', 'Commit author login missing', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE author_login IS NULL)
    FROM core.commit_details
    UNION ALL
    SELECT 'DQ-013B', 'Commit committer login missing', 'INFO', COUNT(*),
           COUNT(*) FILTER (WHERE committer_login IS NULL)
    FROM core.commit_details
    UNION ALL
    SELECT 'DQ-014', 'PR merge or close date precedes creation', 'FAIL', COUNT(*),
           COUNT(*) FILTER (WHERE merged_at < created_at OR closed_at < created_at)
    FROM core.pr_details
    UNION ALL
    SELECT 'DQ-015', 'Merged PR with state other than closed', 'WARN', COUNT(*),
           COUNT(*) FILTER (WHERE merged_at IS NOT NULL AND state IS DISTINCT FROM 'closed')
    FROM core.pr_details
    UNION ALL
    SELECT 'DQ-016', 'Review event count below distinct reviewer count', 'WARN', COUNT(*),
           COUNT(*) FILTER (WHERE num_review_events < num_reviewers)
    FROM core.pr_reviews
)
SELECT check_id, check_name, checked_rows, affected_rows,
       ROUND(100.0 * affected_rows / NULLIF(checked_rows, 0), 2) AS affected_pct,
       CASE WHEN checked_rows = 0 THEN 'NOT_EVALUATED'
            WHEN affected_rows = 0 THEN 'PASS' ELSE on_nonzero END AS status
FROM checks;

COMMIT;

-- 1. Quality checks for the current snapshot.
SELECT * FROM dq.check_results ORDER BY check_id;

-- 2. Global PR reconciliation: net and absolute discrepancy.
SELECT COUNT(*) AS repositories,
       SUM(reported_prs) AS reported_prs, SUM(review_rows) AS review_rows,
       SUM(review_gap) AS net_gap, SUM(ABS(review_gap)) AS absolute_gap,
       COUNT(*) FILTER (WHERE review_gap <> 0) AS affected_repositories,
       COUNT(*) FILTER (WHERE review_gap < 0) AS negative_gaps,
       COUNT(*) FILTER (WHERE review_gap > 0) AS positive_gaps
FROM dq.repository_reconciliation;

-- 3. Largest global PR reconciliation discrepancies.
SELECT full_name, reported_prs, review_rows, review_gap,
       ROUND(100.0 * review_gap / NULLIF(reported_prs, 0), 2) AS gap_pct
FROM dq.repository_reconciliation
WHERE review_gap <> 0
ORDER BY ABS(review_gap) DESC, full_name
LIMIT 15;

-- 4. Three-source reconciliation for the selected repositories.
SELECT full_name, reported_prs, review_rows, detail_prs,
       review_gap, detail_pr_gap, review_rows - detail_prs AS review_detail_gap,
       reported_commits, detail_commits, commit_gap
FROM dq.repository_reconciliation
WHERE in_cohort
ORDER BY ABS(detail_pr_gap) DESC, full_name;

-- 5. PR key-level discrepancies by repository and direction.
SELECT r.full_name, g.gap_type, COUNT(*) AS missing_keys
FROM dq.pr_key_gaps g
JOIN core.repositories r ON r.id = g.repository_id
GROUP BY r.full_name, g.gap_type
ORDER BY missing_keys DESC, r.full_name, g.gap_type;

-- 6. PR key-level discrepancy sample.
SELECT r.full_name, g.pr_number, g.gap_type, g.created_at
FROM dq.pr_key_gaps g
JOIN core.repositories r ON r.id = g.repository_id
ORDER BY r.full_name, g.pr_number, g.gap_type
LIMIT 50;

-- 7. Repository name changes for mapping maintenance.
SELECT r.id AS repository_id, r.full_name, m.repo_resolved_name
FROM core.repositories r
JOIN core.repo_metrics m ON m.repository_id = r.id
WHERE m.repo_resolved_name IS DISTINCT FROM r.full_name;
