-- Create repository and historical metric tables.

BEGIN;

CREATE TABLE core.repositories (
    id BIGINT PRIMARY KEY,
    full_name TEXT NOT NULL UNIQUE,
    language TEXT,
    size BIGINT,
    has_issues BOOLEAN,
    open_issues_count INTEGER,
    has_projects BOOLEAN,
    created_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ,
    pushed_at TIMESTAMPTZ,
    watchers_count INTEGER,
    archived BOOLEAN,
    disabled BOOLEAN,
    allow_forking BOOLEAN,
    forks_count INTEGER,
    is_template BOOLEAN,
    visibility TEXT,
    default_branch TEXT,
    stargazers_count INTEGER,
    owner_type TEXT,
    license_key TEXT,
    topics TEXT,
    description TEXT
);

INSERT INTO core.repositories
SELECT
    id::BIGINT,
    full_name,
    language,
    size::BIGINT,
    has_issues::BOOLEAN,
    open_issues_count::INTEGER,
    has_projects::BOOLEAN,
    created_at::TIMESTAMPTZ,
    updated_at::TIMESTAMPTZ,
    pushed_at::TIMESTAMPTZ,
    watchers_count::INTEGER,
    archived::BOOLEAN,
    disabled::BOOLEAN,
    allow_forking::BOOLEAN,
    forks_count::INTEGER,
    is_template::BOOLEAN,
    visibility,
    default_branch,
    stargazers_count::INTEGER,
    owner_type,
    license_key,
    topics,
    description
FROM raw.repositories;

CREATE TABLE core.repo_metrics (
    repository_id BIGINT PRIMARY KEY
        REFERENCES core.repositories(id),

    repo_resolved_name TEXT,

    commits INTEGER NOT NULL
        CHECK (commits >= 0),

    pull_requests INTEGER NOT NULL
        CHECK (pull_requests >= 0),

    issues INTEGER NOT NULL
        CHECK (issues >= 0),

    contributors INTEGER NOT NULL
        CHECK (contributors >= 0)
);

INSERT INTO core.repo_metrics
SELECT
    r.id,
    m.repo_resolved_name,
    m.commits::INTEGER,
    m.pull_requests::INTEGER,
    m.issues::INTEGER,
    m.contributors::INTEGER
FROM raw.repo_metrics m
JOIN core.repositories r
    ON m.full_name = r.full_name;

COMMIT;
