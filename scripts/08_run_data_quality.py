import csv
from collections import Counter
from getpass import getpass
from pathlib import Path

import psycopg

password = getpass("PostgreSQL password: ")

with psycopg.connect(
    dbname="engineering_metrics",
    user="postgres",
    password=password,
    host="localhost",
    port=5432
) as conn:
    with conn.cursor() as cur:
        # Evaluate all checks against one consistent database snapshot.
        cur.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
        cur.execute("""
            SELECT check_id, check_name, checked_rows, affected_rows,
                   ROUND(100.0 * affected_rows / NULLIF(checked_rows, 0), 6),
                   status
            FROM dq.all_check_results
            ORDER BY check_id
        """)
        results = cur.fetchall()

        if len(results) != 23:
            raise ValueError(f"Expected 23 checks, received {len(results)}")

        cur.execute("""
            INSERT INTO dq.check_runs DEFAULT VALUES
            RETURNING run_id, checked_at
        """)
        run_id, checked_at = cur.fetchone()

        history_rows = []
        for row in results:
            history_rows.append((run_id, *row))

        cur.executemany("""
            INSERT INTO dq.check_history (
                run_id, check_id, check_name, checked_rows,
                affected_rows, affected_pct, status
            ) VALUES (%s, %s, %s, %s, %s, %s, %s)
        """, history_rows)

# Export the committed run without modifying previous reports.
report_dir = Path(__file__).resolve().parents[1] / "reports" / "dq"
report_dir.mkdir(parents=True, exist_ok=True)
report_path = report_dir / f"dq_run_{run_id}.csv"

with report_path.open("w", encoding="utf-8-sig", newline="") as file:
    writer = csv.writer(file)
    writer.writerow([
        "run_id", "checked_at", "check_id", "check_name", "checked_rows",
        "affected_rows", "affected_pct", "status"
    ])
    for row in results:
        writer.writerow((run_id, checked_at.isoformat(), *row))

counts = Counter(row[-1] for row in results)
print(f"\nRun ID: {run_id}")
print(f"Checked at: {checked_at.isoformat()}")
print(f"Total checks: {len(results)}")
for status in ["PASS", "INFO", "WARN", "FAIL", "NOT_EVALUATED"]:
    print(f"{status}: {counts[status]}")

print("\nChecks requiring investigation:")
for check_id, check_name, checked, affected, pct, status in results:
    if status in ("FAIL", "WARN", "NOT_EVALUATED"):
        print(f"{check_id} | {status} | {affected}/{checked} | {check_name}")

print(f"\nReport: {report_path}")
print("Data quality run completed")
