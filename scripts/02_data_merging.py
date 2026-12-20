from pathlib import Path

import pandas as pd

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

repositories = pd.read_csv(DATA_DIR / "raw/filtered_DE_repositories.csv")
metrics = pd.read_csv(DATA_DIR / "raw/DE_repo_metrics.csv")

# Validate repository name keys before joining source tables.
for name, frame in [("repositories", repositories), ("metrics", metrics)]:
    print(name, "shape:", frame.shape)
    print("Missing names:", frame["full_name"].isna().sum())
    print("Unique names:", frame["full_name"].is_unique)
    if frame["full_name"].isna().any():
        raise ValueError(f"Missing repository names in {name}")

merged = repositories.merge(metrics, on="full_name", how="inner", validate="one_to_one")
print("Joined rows:", len(merged))
print("Unmatched repository names:", len(repositories) - len(merged))
print("Unmatched metric names:", len(metrics) - len(merged))

# Inspect historical activity and repository creation dates.
filtered = merged[(merged["commits"] >= 100) & (merged["pull_requests"] >= 100)]
print("Repositories with at least 100 commits and PRs:", len(filtered))
print("PRs by language:")
print(filtered.groupby("language", dropna=False)["pull_requests"].sum().sort_values(ascending=False))

merged["created_at"] = pd.to_datetime(merged["created_at"], utc=True)
print("Repositories by creation year:")
print(merged.groupby(merged["created_at"].dt.year).size())
