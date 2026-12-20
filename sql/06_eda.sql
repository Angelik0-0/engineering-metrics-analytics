-- Explore activity and source coverage.

-- Repository population by primary language; lifetime published metrics.
SELECT
    COALESCE(r.language, 'Unknown') AS language,
    COUNT(*) AS repositories,
    SUM(m.commits) AS reported_commits,
    SUM(m.pull_requests) AS reported_prs
FROM core.repositories r
JOIN core.repo_metrics m ON r.id = m.repository_id
GROUP BY COALESCE(r.language, 'Unknown')
ORDER BY repositories DESC, language;

-- Cohort composition and lifetime coverage by PR volume band.
SELECT
    c.band,
    COUNT(*) AS repositories,
    COUNT(*) FILTER (WHERE c.selection_reason = 'stratified_core') AS core_repositories,
    COUNT(*) FILTER (WHERE c.selection_reason = 'largest_absolute_pr_gap') AS gap_repositories,
    SUM(m.commits) AS reported_commits,
    SUM(m.pull_requests) AS reported_prs
FROM core.repository_cohort c
JOIN core.repo_metrics m USING (repository_id)
GROUP BY c.band
ORDER BY MIN(m.pull_requests);

-- Monthly cohort activity, 2024-2025 UTC; creation and merge are separate events.
WITH months AS (
    SELECT generate_series(
        TIMESTAMP '2024-01-01', TIMESTAMP '2025-12-01', INTERVAL '1 month'
    )::DATE AS month
), created AS (
    SELECT date_trunc('month', created_at AT TIME ZONE 'UTC')::DATE AS month,
           COUNT(*) AS prs_created
    FROM core.pr_details
    WHERE created_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND created_at < TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY 1
), merged AS (
    SELECT date_trunc('month', merged_at AT TIME ZONE 'UTC')::DATE AS month,
           COUNT(*) AS prs_merged
    FROM core.pr_details
    WHERE merged_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND merged_at < TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY 1
), commits AS (
    SELECT date_trunc('month', committer_date AT TIME ZONE 'UTC')::DATE AS month,
           COUNT(*) AS commits
    FROM core.commit_details
    WHERE committer_date >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND committer_date < TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY 1
)
SELECT
    m.month,
    COALESCE(p.prs_created, 0) AS prs_created,
    COALESCE(q.prs_merged, 0) AS prs_merged,
    COALESCE(c.commits, 0) AS commits
FROM months m
LEFT JOIN created p USING (month)
LEFT JOIN merged q USING (month)
LEFT JOIN commits c USING (month)
ORDER BY m.month;

-- Repository activity; aggregate facts separately to preserve grain.
WITH prs AS (
    SELECT repository_id, COUNT(*) AS prs_created
    FROM core.pr_details
    WHERE created_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND created_at < TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY repository_id
), commits AS (
    SELECT repository_id, COUNT(*) AS commits
    FROM core.commit_details
    WHERE committer_date >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
      AND committer_date < TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY repository_id
)
SELECT
    r.full_name,
    r.language,
    c.band,
    COALESCE(p.prs_created, 0) AS prs_created,
    COALESCE(k.commits, 0) AS commits
FROM core.repository_cohort c
JOIN core.repositories r ON r.id = c.repository_id
LEFT JOIN prs p USING (repository_id)
LEFT JOIN commits k USING (repository_id)
ORDER BY prs_created DESC, r.full_name;

-- PR outcomes for the creation cohort; status at source snapshot, not period end.
SELECT
    state,
    merged_at IS NOT NULL AS has_merge_date,
    COUNT(*) AS prs
FROM core.pr_details
WHERE created_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
  AND created_at < TIMESTAMPTZ '2026-01-01 00:00:00+00'
GROUP BY state, merged_at IS NOT NULL
ORDER BY state, has_merge_date;

-- Review coverage for PRs created in 2024-2025; missing records are not zero events.
SELECT
    c.band,
    COUNT(*) AS prs_created,
    COUNT(v.pr_number) AS prs_with_review_record,
    COUNT(*) FILTER (WHERE v.pr_number IS NULL) AS prs_without_review_record,
    COUNT(*) FILTER (WHERE v.num_review_events > 0) AS prs_with_recorded_review,
    COUNT(*) FILTER (WHERE v.num_review_events = 0) AS prs_with_zero_recorded_events,
    ROUND(100.0 * COUNT(v.pr_number) / NULLIF(COUNT(*), 0), 2) AS review_record_coverage_pct,
    ROUND(100.0 * COUNT(*) FILTER (WHERE v.num_review_events > 0)
        / NULLIF(COUNT(v.pr_number), 0), 2) AS recorded_review_pct_among_matched
FROM core.pr_details p
JOIN core.repository_cohort c USING (repository_id)
LEFT JOIN core.pr_reviews v
    ON p.repository_id = v.repository_id AND p.pr_number = v.pr_number
WHERE p.created_at >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
  AND p.created_at < TIMESTAMPTZ '2026-01-01 00:00:00+00'
GROUP BY c.band
ORDER BY MIN(CASE c.band WHEN '100-499' THEN 1 WHEN '500-4999' THEN 2 ELSE 3 END);

-- Detected CI services across the full repository population.
SELECT
    service_name,
    COUNT(*) AS repositories
FROM core.ci_services
GROUP BY service_name
ORDER BY repositories DESC, service_name;

-- CI configuration changes within the cohort; path records vs unique commits.
SELECT
    r.full_name,
    COUNT(*) AS ci_path_change_records,
    COUNT(DISTINCT k.commit_sha) AS unique_ci_commits
FROM core.ci_commits k
JOIN core.repository_cohort c USING (repository_id)
JOIN core.repositories r ON r.id = k.repository_id
WHERE k.committer_date >= TIMESTAMPTZ '2024-01-01 00:00:00+00'
  AND k.committer_date < TIMESTAMPTZ '2026-01-01 00:00:00+00'
GROUP BY r.full_name
ORDER BY unique_ci_commits DESC, r.full_name;
