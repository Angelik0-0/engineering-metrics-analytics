-- Create typed event, cohort and CI tables.

BEGIN;

CREATE TABLE core.repository_cohort (
    repository_id BIGINT PRIMARY KEY REFERENCES core.repositories(id),
    band TEXT NOT NULL CHECK (band IN ('100-499', '500-4999', '5000+')),
    selection_reason TEXT NOT NULL CHECK (selection_reason IN
        ('stratified_core', 'largest_absolute_pr_gap'))
);

INSERT INTO core.repository_cohort (repository_id, band, selection_reason)
SELECT r.id, c.band, c.selection_reason
FROM raw.repository_cohort c
LEFT JOIN core.repositories r
    ON c.full_name = r.full_name AND c.id::BIGINT = r.id;

CREATE TABLE core.repo_interactions (
    repository_id BIGINT PRIMARY KEY REFERENCES core.repositories(id),
    contribution_commits INTEGER NOT NULL CHECK (contribution_commits >= 0),
    maintenance_issues INTEGER NOT NULL CHECK (maintenance_issues >= 0),
    process_issues INTEGER NOT NULL CHECK (process_issues >= 0),
    review_issues INTEGER NOT NULL CHECK (review_issues >= 0),
    discussion_issues INTEGER NOT NULL CHECK (discussion_issues >= 0),
    maintenance_prs INTEGER NOT NULL CHECK (maintenance_prs >= 0),
    process_prs INTEGER NOT NULL CHECK (process_prs >= 0),
    review_prs INTEGER NOT NULL CHECK (review_prs >= 0),
    discussion_prs INTEGER NOT NULL CHECK (discussion_prs >= 0)
);

INSERT INTO core.repo_interactions
SELECT r.id, i.contribution_commits::INTEGER,
       i.maintenance_issues::INTEGER, i.process_issues::INTEGER,
       i.review_issues::INTEGER, i.discussion_issues::INTEGER,
       i.maintenance_prs::INTEGER, i.process_prs::INTEGER,
       i.review_prs::INTEGER, i.discussion_prs::INTEGER
FROM raw.repo_interactions i
LEFT JOIN core.repositories r ON i.full_name = r.full_name;

CREATE TABLE core.gha_runs (
    repository_id BIGINT PRIMARY KEY REFERENCES core.repositories(id),
    gha_run_count BIGINT NOT NULL CHECK (gha_run_count >= 0),
    travis_build_count BIGINT CHECK (travis_build_count >= 0)
);

INSERT INTO core.gha_runs
SELECT r.id, g.gha_run_count::BIGINT,
       NULLIF(g.travis_build_count, '')::BIGINT
FROM raw.gha_runs g
LEFT JOIN core.repositories r ON g.full_name = r.full_name;

CREATE TABLE core.pr_reviews (
    repository_id BIGINT REFERENCES core.repositories(id),
    pr_number INTEGER CHECK (pr_number > 0),
    merger_login TEXT,
    num_reviewers INTEGER NOT NULL CHECK (num_reviewers >= 0),
    reviewers TEXT,
    approved_by TEXT,
    changes_requested_by TEXT,
    num_review_events INTEGER NOT NULL CHECK (num_review_events >= 0),
    PRIMARY KEY (repository_id, pr_number)
);

INSERT INTO core.pr_reviews
SELECT r.id, v.pr_number::INTEGER, NULLIF(v.merger_login, ''),
       v.num_reviewers::INTEGER, NULLIF(v.reviewers, ''),
       NULLIF(v.approved_by, ''), NULLIF(v.changes_requested_by, ''),
       v.num_review_events::INTEGER
FROM raw.pr_reviews v
LEFT JOIN core.repositories r ON v.full_name = r.full_name;

CREATE TABLE core.pr_details (
    repository_id BIGINT REFERENCES core.repository_cohort(repository_id),
    pr_number INTEGER CHECK (pr_number > 0),
    user_login TEXT,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ,
    closed_at TIMESTAMPTZ,
    merged_at TIMESTAMPTZ,
    state TEXT,
    draft BOOLEAN,
    merge_commit_sha TEXT,
    PRIMARY KEY (repository_id, pr_number)
);

INSERT INTO core.pr_details
SELECT r.id, p.pr_number::INTEGER, NULLIF(p.user_login, ''),
       NULLIF(p.created_at, '')::TIMESTAMPTZ,
       NULLIF(p.updated_at, '')::TIMESTAMPTZ,
       NULLIF(p.closed_at, '')::TIMESTAMPTZ,
       NULLIF(p.merged_at, '')::TIMESTAMPTZ,
       p.state, NULLIF(p.draft, '')::BOOLEAN,
       NULLIF(p.merge_commit_sha, '')
FROM raw.pr_details p
LEFT JOIN core.repositories r ON p.full_name = r.full_name;

CREATE TABLE core.commit_details (
    repository_id BIGINT REFERENCES core.repository_cohort(repository_id),
    commit_sha TEXT CHECK (commit_sha ~ '^[0-9a-f]{40}$'),
    parent_sha TEXT,
    author_login TEXT,
    author_date TIMESTAMPTZ NOT NULL,
    committer_login TEXT,
    committer_date TIMESTAMPTZ NOT NULL,
    comment_count INTEGER CHECK (comment_count >= 0),
    PRIMARY KEY (repository_id, commit_sha)
);

INSERT INTO core.commit_details
SELECT r.id, c.commit_sha, NULLIF(c.parent_sha, ''),
       NULLIF(c.author_login, ''), c.author_date::TIMESTAMPTZ,
       NULLIF(c.committer_login, ''), c.committer_date::TIMESTAMPTZ,
       c.comment_count::INTEGER
FROM raw.commit_details c
LEFT JOIN core.repositories r ON c.full_name = r.full_name;

CREATE TABLE core.ci_commits (
    repository_id BIGINT REFERENCES core.repositories(id),
    configuration_file TEXT,
    commit_sha TEXT CHECK (commit_sha ~ '^[0-9a-f]{40}$'),
    parent_sha TEXT,
    author_login TEXT,
    author_date TIMESTAMPTZ NOT NULL,
    committer_login TEXT,
    committer_date TIMESTAMPTZ NOT NULL,
    comment_count INTEGER CHECK (comment_count >= 0),
    PRIMARY KEY (repository_id, configuration_file, commit_sha)
);

INSERT INTO core.ci_commits
SELECT r.id, c.configuration_file, c.commit_sha,
       NULLIF(c.parent_sha, ''), NULLIF(c.author_login, ''),
       c.author_date::TIMESTAMPTZ, NULLIF(c.committer_login, ''),
       c.committer_date::TIMESTAMPTZ, c.comment_count::INTEGER
FROM raw.ci_commits c
LEFT JOIN core.repositories r ON c.repo_name = r.full_name;

CREATE TABLE core.ci_services (
    repository_id BIGINT REFERENCES core.repositories(id),
    service_name TEXT,
    PRIMARY KEY (repository_id, service_name)
);

INSERT INTO core.ci_services
SELECT r.id, svc.service_name
FROM raw.ci_services s
LEFT JOIN core.repositories r ON s.repo_name = r.full_name
CROSS JOIN LATERAL jsonb_array_elements_text(
    replace(s.ci_services_list, chr(39), chr(34))::JSONB
) AS svc(service_name);

CREATE TABLE core.ci_configuration_counts (
    repository_id BIGINT REFERENCES core.repositories(id),
    configuration_file TEXT,
    commit_count INTEGER NOT NULL CHECK (commit_count >= 0),
    PRIMARY KEY (repository_id, configuration_file)
);

INSERT INTO core.ci_configuration_counts
SELECT r.id, cfg.configuration_file, cfg.commit_count::INTEGER
FROM raw.ci_services s
LEFT JOIN core.repositories r ON s.repo_name = r.full_name
CROSS JOIN LATERAL (VALUES
    ('.github/workflows', s.".github/workflows"),
    ('.travis.yml', s.".travis.yml"),
    ('circle.yml', s."circle.yml"),
    ('.circleci/config.yml', s.".circleci/config.yml"),
    ('.gitlab-ci.yml', s.".gitlab-ci.yml"),
    ('.appveyor.yml', s.".appveyor.yml"),
    ('appveyor.yml', s."appveyor.yml"),
    ('azure-pipelines.yml', s."azure-pipelines.yml"),
    ('bitbucket-pipelines.yml', s."bitbucket-pipelines.yml"),
    ('.cirrus.yml', s.".cirrus.yml"),
    ('.scrutinizer.yml', s.".scrutinizer.yml"),
    ('codeship-services.yml', s."codeship-services.yml"),
    ('.semaphore/semaphore.yml', s.".semaphore/semaphore.yml"),
    ('wercker.yml', s."wercker.yml"),
    ('Jenkinsfile', s."Jenkinsfile"),
    ('bitrise.yml', s."bitrise.yml"),
    ('bamboo.yml', s."bamboo.yml"),
    ('.gocd.yaml', s.".gocd.yaml"),
    ('codemagic.yaml', s."codemagic.yaml")
) AS cfg(configuration_file, commit_count)
WHERE NULLIF(cfg.commit_count, '') IS NOT NULL;

CREATE INDEX idx_pr_details_created_at ON core.pr_details (created_at);
CREATE INDEX idx_pr_details_merged_at ON core.pr_details (merged_at);
CREATE INDEX idx_commit_details_committer_date ON core.commit_details (committer_date);
CREATE INDEX idx_ci_commits_committer_date ON core.ci_commits (committer_date);

COMMIT;
