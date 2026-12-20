from pathlib import Path

import pandas as pd

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

cohort = pd.read_csv(DATA_DIR / "reference/repository_cohort.csv")

repo_names = cohort["full_name"]

print("Cohort size:", len(cohort))

(DATA_DIR / "prepared").mkdir(parents=True, exist_ok=True)

pr_columns = [
    "full_name",
    "pr_number",
    "user_login",
    "created_at",
    "updated_at",
    "closed_at",
    "merged_at",
    "state",
    "draft",
    "merge_commit_sha"
]

pr_parts = []
pr_total = 0

# Keep full event history for historical reconciliation.
for chunk in pd.read_csv(
    DATA_DIR / "raw/DE_all_pr_details.csv",
    usecols=pr_columns,
    chunksize=50000
):
    pr_total += len(chunk)

    filtered = chunk[
        chunk["full_name"].isin(repo_names)
    ]

    pr_parts.append(filtered)

pr_details = pd.concat(pr_parts, ignore_index=True)

print("\nPR DETAILS")
print("Original rows:", pr_total)
print("Selected rows:", len(pr_details))
print("Repositories:", pr_details["full_name"].nunique())

print("\nMissing values:")
print(pr_details.isna().sum())

print("\nDuplicate keys:")
print(pr_details.duplicated(
    ["full_name", "pr_number"]
).sum())

print("\nMissing key values:")
print(pr_details[["full_name", "pr_number"]].isna().sum())

for column in ["created_at", "updated_at",
               "closed_at", "merged_at"]:

    dates = pd.to_datetime(
        pr_details[column],
        utc=True,
        errors="coerce"
    )

    invalid = pr_details[column].notna() & dates.isna()

    print("\nColumn:", column)
    print("Min:", dates.min())
    print("Max:", dates.max())
    print("Invalid dates:", invalid.sum())

created = pd.to_datetime(
    pr_details["created_at"],
    utc=True,
    errors="coerce"
)

pr_period = pr_details[
    (created >= "2024-01-01") &
    (created < "2026-01-01")
]

print("\nPRs created in 2024-2025:", len(pr_period))

pr_details.to_csv(
    DATA_DIR / "prepared/pr_details.csv",
    index=False
)

# Commit selection uses the same fixed repository cohort.
commit_columns = [
    "full_name",
    "commit_sha",
    "parent_sha",
    "author_login",
    "author_date",
    "committer_login",
    "committer_date",
    "comment_count"
]

commit_parts = []
commit_total = 0

for chunk in pd.read_csv(
    DATA_DIR / "raw/DE_all_commits_details.csv",
    usecols=commit_columns,
    chunksize=50000
):
    commit_total += len(chunk)

    filtered = chunk[
        chunk["full_name"].isin(repo_names)
    ]

    commit_parts.append(filtered)

commit_details = pd.concat(
    commit_parts,
    ignore_index=True
)

print("\nCOMMIT DETAILS")
print("Original rows:", commit_total)
print("Selected rows:", len(commit_details))
print("Repositories:", commit_details["full_name"].nunique())

print("\nMissing values:")
print(commit_details.isna().sum())

print("\nDuplicate keys:")
print(commit_details.duplicated(
    ["full_name", "commit_sha"]
).sum())

print("\nMissing key values:")
print(commit_details[["full_name", "commit_sha"]].isna().sum())

for column in ["author_date", "committer_date"]:

    dates = pd.to_datetime(
        commit_details[column],
        utc=True,
        errors="coerce"
    )

    invalid = commit_details[column].notna() & dates.isna()

    print("\nColumn:", column)
    print("Min:", dates.min())
    print("Max:", dates.max())
    print("Invalid dates:", invalid.sum())

committed = pd.to_datetime(
    commit_details["committer_date"],
    utc=True,
    errors="coerce"
)

commit_period = commit_details[
    (committed >= "2024-01-01") &
    (committed < "2026-01-01")
]

print("\nCommits in 2024-2025:", len(commit_period))

commit_details.to_csv(
    DATA_DIR / "prepared/commit_details.csv",
    index=False
)

print("\nData preparation completed")
