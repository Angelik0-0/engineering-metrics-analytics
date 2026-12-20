-- Validate core cardinalities and source reconciliations.

SELECT 'repositories' AS table_name, COUNT(*) AS actual_rows, 1952 AS expected_rows FROM core.repositories
UNION ALL SELECT 'repo_metrics', COUNT(*), 1952 FROM core.repo_metrics
UNION ALL SELECT 'repository_cohort', COUNT(*), 34 FROM core.repository_cohort
UNION ALL SELECT 'repo_interactions', COUNT(*), 1851 FROM core.repo_interactions
UNION ALL SELECT 'gha_runs', COUNT(*), 1952 FROM core.gha_runs
UNION ALL SELECT 'pr_reviews', COUNT(*), 683103 FROM core.pr_reviews
UNION ALL SELECT 'pr_details', COUNT(*), 308656 FROM core.pr_details
UNION ALL SELECT 'commit_details', COUNT(*), 329891 FROM core.commit_details
UNION ALL SELECT 'ci_commits', COUNT(*), 55579 FROM core.ci_commits
UNION ALL SELECT 'ci_services', COUNT(*), 1555 FROM core.ci_services
UNION ALL SELECT 'ci_configuration_counts', COUNT(*), 1504 FROM core.ci_configuration_counts;

SELECT r.full_name, s.ci_services_count::INTEGER AS reported,
       COUNT(c.service_name) AS actual
FROM raw.ci_services s
JOIN core.repositories r ON s.repo_name = r.full_name
LEFT JOIN core.ci_services c ON r.id = c.repository_id
GROUP BY r.full_name, s.ci_services_count
HAVING s.ci_services_count::INTEGER <> COUNT(c.service_name);

WITH detail AS (
    SELECT repository_id, configuration_file, COUNT(*) AS actual
    FROM core.ci_commits
    GROUP BY repository_id, configuration_file
)
SELECT COALESCE(a.repository_id, d.repository_id) AS repository_id,
       COALESCE(a.configuration_file, d.configuration_file) AS configuration_file,
       a.commit_count AS reported, d.actual
FROM core.ci_configuration_counts a
FULL JOIN detail d USING (repository_id, configuration_file)
WHERE a.commit_count IS DISTINCT FROM d.actual;

SELECT COUNT(*) AS pr_rows, COUNT(DISTINCT repository_id) AS repositories
FROM core.pr_details
WHERE created_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
  AND created_at < TIMESTAMPTZ '2026-01-01 00:00:00+00';

SELECT COUNT(*) AS commit_rows, COUNT(DISTINCT repository_id) AS repositories
FROM core.commit_details
WHERE committer_date >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
  AND committer_date < TIMESTAMPTZ '2026-01-01 00:00:00+00';
