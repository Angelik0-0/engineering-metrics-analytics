-- Store data quality run history.

BEGIN;

CREATE TABLE IF NOT EXISTS dq.check_runs (
    run_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    checked_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE IF NOT EXISTS dq.check_history (
    run_id BIGINT NOT NULL REFERENCES dq.check_runs(run_id),
    check_id TEXT NOT NULL,
    check_name TEXT NOT NULL,
    checked_rows BIGINT NOT NULL CHECK (checked_rows >= 0),
    affected_rows BIGINT NOT NULL CHECK (affected_rows BETWEEN 0 AND checked_rows),
    affected_pct NUMERIC(9, 6),
    status TEXT NOT NULL CHECK (status IN ('PASS', 'INFO', 'WARN', 'FAIL', 'NOT_EVALUATED')),
    PRIMARY KEY (run_id, check_id),
    CHECK (affected_pct IS NULL OR affected_pct BETWEEN 0 AND 100),
    CHECK ((checked_rows = 0 AND affected_pct IS NULL AND status = 'NOT_EVALUATED')
        OR (checked_rows > 0 AND affected_pct IS NOT NULL AND
            ((affected_rows = 0 AND status = 'PASS')
             OR (affected_rows > 0 AND status IN ('INFO', 'WARN', 'FAIL')))))
);

CREATE OR REPLACE VIEW dq.run_summary AS
SELECT r.run_id, r.checked_at, COUNT(h.check_id) AS checks,
       COUNT(*) FILTER (WHERE h.status = 'PASS') AS passed,
       COUNT(*) FILTER (WHERE h.status = 'INFO') AS info,
       COUNT(*) FILTER (WHERE h.status = 'WARN') AS warnings,
       COUNT(*) FILTER (WHERE h.status = 'FAIL') AS failures,
       COUNT(*) FILTER (WHERE h.status = 'NOT_EVALUATED') AS not_evaluated
FROM dq.check_runs r
JOIN dq.check_history h USING (run_id)
GROUP BY r.run_id, r.checked_at;

CREATE OR REPLACE VIEW dq.check_changes AS
WITH history AS (
    SELECT h.*, r.checked_at,
           LAG(h.run_id) OVER w AS previous_run_id,
           LAG(h.status) OVER w AS previous_status,
           LAG(h.affected_rows) OVER w AS previous_affected_rows,
           LAG(h.checked_rows) OVER w AS previous_checked_rows
    FROM dq.check_history h
    JOIN dq.check_runs r USING (run_id)
    WINDOW w AS (PARTITION BY h.check_id ORDER BY r.checked_at, r.run_id)
)
SELECT run_id, checked_at, check_id, check_name, previous_run_id,
       previous_status, status, previous_checked_rows, checked_rows,
       previous_affected_rows, affected_rows,
       affected_rows - previous_affected_rows AS affected_delta
FROM history
WHERE previous_run_id IS NOT NULL
  AND (status IS DISTINCT FROM previous_status
       OR affected_rows IS DISTINCT FROM previous_affected_rows
       OR checked_rows IS DISTINCT FROM previous_checked_rows);

COMMIT;
