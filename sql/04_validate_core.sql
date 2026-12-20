-- Validate repository and metric control totals.

SELECT COUNT(*) FROM core.repositories;

SELECT COUNT(*) FROM core.repo_metrics;

SELECT
    SUM(commits) AS total_commits,
    SUM(pull_requests) AS total_prs
FROM core.repo_metrics;
