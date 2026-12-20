-- Validate the imported raw snapshot.

-- Check database

SELECT current_database();

-- Check imported tables

SELECT table_name
FROM information_schema.tables
WHERE table_schema = 'raw'
ORDER BY table_name;

-- Check repository keys

SELECT
    COUNT(*) AS total_rows,
    COUNT(DISTINCT id) AS unique_ids,
    COUNT(DISTINCT full_name) AS unique_names
FROM raw.repositories;

-- Check PR count

SELECT COUNT(*)
FROM raw.pr_details;

-- Check commit count

SELECT COUNT(*)
FROM raw.commit_details;

-- Check PR duplicate keys

SELECT full_name, pr_number, COUNT(*)
FROM raw.pr_details
GROUP BY full_name, pr_number
HAVING COUNT(*) > 1;

-- Check commit duplicate keys

SELECT full_name, commit_sha, COUNT(*)
FROM raw.commit_details
GROUP BY full_name, commit_sha
HAVING COUNT(*) > 1;

-- Check CI commit SHA format

SELECT COUNT(*) AS invalid_sha
FROM raw.ci_commits
WHERE commit_sha IS NULL
   OR commit_sha !~ '^[0-9a-f]{40}$';

-- Check CI commits after correction

SELECT
    repo_name,
    configuration_file,
    commit_sha,
    author_date,
    committer_date,
    comment_count
FROM raw.ci_commits
LIMIT 10;
