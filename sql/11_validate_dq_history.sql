-- Validate data quality monitoring history.

-- Run history and status distribution.
SELECT * FROM dq.run_summary ORDER BY run_id DESC;

-- Latest completed run: unresolved deviations and unevaluated checks.
SELECT check_id, check_name, checked_rows, affected_rows, affected_pct, status
FROM dq.check_history
WHERE run_id = (SELECT MAX(run_id) FROM dq.check_runs)
  AND status IN ('FAIL', 'WARN', 'NOT_EVALUATED')
ORDER BY CASE status WHEN 'FAIL' THEN 1 WHEN 'WARN' THEN 2 ELSE 3 END, check_id;

-- Changes in check results between observations.
SELECT * FROM dq.check_changes ORDER BY checked_at DESC, run_id DESC, check_id;

-- Snapshot completeness for the current 23-check register.
SELECT r.run_id, COUNT(h.check_id) AS stored_checks
FROM dq.check_runs r
LEFT JOIN dq.check_history h USING (run_id)
GROUP BY r.run_id
HAVING COUNT(h.check_id) <> 23;
