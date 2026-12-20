from pathlib import Path

import pandas as pd

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

repositories = pd.read_csv(DATA_DIR / "raw/filtered_DE_repositories.csv")
metrics = pd.read_csv(DATA_DIR / "raw/DE_repo_metrics.csv")
reviews = pd.read_csv(DATA_DIR / "raw/DE_all_pr_reviews_graphql.csv")

print("Reviews shape:", reviews.shape)
print(reviews.columns)
print(reviews.head())

print("Missing PR keys:")
print(reviews[["full_name", "pr_number"]].isna().sum())
print("Duplicate PR keys:", reviews.duplicated(["full_name", "pr_number"]).sum())

if reviews[["full_name", "pr_number"]].isna().any().any():
    raise ValueError("Missing PR keys")
if reviews.duplicated(["full_name", "pr_number"]).any():
    raise ValueError("Duplicate PR keys")

# One row per repository and PR in the review source.
review_counts = reviews.groupby("full_name").size().reset_index(name="review_rows")

merged = repositories.merge(metrics, on="full_name", how="inner", validate="one_to_one")
merged = merged.merge(review_counts, on="full_name", how="left", validate="one_to_one")

print("Repositories with review rows:", merged["review_rows"].notna().sum())
print("Repositories without review rows:", merged["review_rows"].isna().sum())

merged["review_rows"] = merged["review_rows"].fillna(0).astype(int)
merged["review_minus_reported_prs"] = merged["review_rows"] - merged["pull_requests"]

print("Reported PRs:", merged["pull_requests"].sum())
print("PR rows in reviews:", merged["review_rows"].sum())
print("Total difference:", merged["review_minus_reported_prs"].sum())

print("Equal:", len(merged[merged["review_minus_reported_prs"] == 0]))
print("Fewer review rows:", len(merged[merged["review_minus_reported_prs"] < 0]))
print("More review rows:", len(merged[merged["review_minus_reported_prs"] > 0]))

merged["abs_gap"] = merged["review_minus_reported_prs"].abs()
print("Absolute difference:", merged["abs_gap"].sum())
differences = merged[merged["abs_gap"] > 0]
print(differences.sort_values("abs_gap", ascending=False)[
    ["full_name", "pull_requests", "review_rows", "review_minus_reported_prs"]
].head(10))
