import csv
from getpass import getpass
from pathlib import Path

import psycopg
from psycopg import sql

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

password = getpass("PostgreSQL password: ")

files = [
    ("repositories", DATA_DIR / "raw/filtered_DE_repositories.csv"),
    ("repo_metrics", DATA_DIR / "raw/DE_repo_metrics.csv"),
    ("repo_interactions", DATA_DIR / "raw/DE_repo_interactions.csv"),
    ("gha_runs", DATA_DIR / "raw/DE_repo_gha_runs_counts.csv"),
    ("ci_services", DATA_DIR / "raw/DE_ci_services.csv"),
    ("ci_commits", DATA_DIR / "raw/DE_commits_per_ci_files.csv"),
    ("pr_reviews", DATA_DIR / "raw/DE_all_pr_reviews_graphql.csv"),
    ("repository_cohort", DATA_DIR / "reference/repository_cohort.csv"),
    ("pr_details", DATA_DIR / "prepared/pr_details.csv"),
    ("commit_details", DATA_DIR / "prepared/commit_details.csv")
]

total_rows = 0

with psycopg.connect(
    dbname="engineering_metrics",
    user="postgres",
    password=password,
    host="localhost",
    port=5432
) as conn:

    with conn.cursor() as cur:

        for table_name, file_path in files:

            print("\nLoading:", table_name)

            with open(file_path, encoding="utf-8-sig",
                      newline="") as file:

                columns = next(csv.reader(file))

            # Repair the known shifted header without changing the source CSV.
            if table_name == "ci_commits":

                if len(columns) != 15 or columns[1] != "language":
                    raise ValueError("Unexpected CI commits header")

                columns.remove("language")

                (DATA_DIR / "prepared").mkdir(parents=True, exist_ok=True)

                corrected_path = DATA_DIR / "prepared/ci_commits.csv"

                with open(file_path, encoding="utf-8-sig",
                          newline="") as source:

                    with open(corrected_path, "w",
                              encoding="utf-8", newline="") as output:

                        reader = csv.reader(source)
                        writer = csv.writer(output)

                        next(reader)
                        writer.writerow(columns)

                        for row in reader:

                            if len(row) != 15 or row[-1] != "":
                                raise ValueError("Unexpected CI commits row")

                            writer.writerow(row[:-1])

                file_path = corrected_path

                print("CI commits file corrected")

            table = sql.Identifier("raw", table_name)

            column_definitions = []
            column_names = []

            for column in columns:

                column_definitions.append(
                    sql.SQL("{} TEXT").format(
                        sql.Identifier(column)
                    )
                )

                column_names.append(sql.Identifier(column))

            cur.execute(
                sql.SQL(
                    "CREATE TABLE IF NOT EXISTS {} ({})"
                ).format(
                    table,
                    sql.SQL(", ").join(column_definitions)
                )
            )

            # Replace the raw snapshot within the loading transaction.
            cur.execute(
                sql.SQL("TRUNCATE TABLE {}").format(table)
            )

            copy_query = sql.SQL(
                "COPY {} ({}) FROM STDIN "
                "WITH (FORMAT CSV, HEADER TRUE, ENCODING 'UTF8')"
            ).format(
                table,
                sql.SQL(", ").join(column_names)
            )

            with open(file_path, "rb") as file:

                with cur.copy(copy_query) as copy:

                    block = file.read(1024 * 1024)

                    while block:

                        copy.write(block)

                        block = file.read(1024 * 1024)

            cur.execute(
                sql.SQL("SELECT COUNT(*) FROM {}").format(table)
            )

            row_count = cur.fetchone()[0]

            total_rows += row_count

            print("Loaded rows:", row_count)

print("\nTotal loaded rows:", total_rows)
print("Data loading completed")
