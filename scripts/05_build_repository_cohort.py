from pathlib import Path

import pandas as pd

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

repositories = pd.read_csv(DATA_DIR / "raw/filtered_DE_repositories.csv")
metrics = pd.read_csv(DATA_DIR / "raw/DE_repo_metrics.csv")
reviews = pd.read_csv(DATA_DIR / "raw/DE_all_pr_reviews_graphql.csv")

if reviews[["full_name", "pr_number"]].isna().any().any():
    raise ValueError("Missing PR keys")
if reviews.duplicated(["full_name", "pr_number"]).any():
    raise ValueError("Duplicate PR keys")

review_counts = reviews.groupby("full_name").size().reset_index(name="review_rows")

merged = metrics.merge(repositories, on="full_name", how="inner", validate="one_to_one")
merged = merged.merge(review_counts, on="full_name", how="left", validate="one_to_one")

merged["created_at"] = pd.to_datetime(merged["created_at"], utc=True)
merged["pushed_at"] = pd.to_datetime(merged["pushed_at"], utc=True)

filtered = merged[
    (merged["commits"] >= 100) &
    (merged["pull_requests"] >= 100) &
    (merged["archived"] == False) &
    (merged["disabled"] == False) &
    (merged["created_at"] < "2024-01-01") &
    (merged["pushed_at"] >= "2025-01-01") &
    (merged["review_rows"].notna())
].copy()

filtered["review_rows"] = filtered["review_rows"].astype(int)
filtered["review_minus_reported_prs"] = filtered["review_rows"] - filtered["pull_requests"]

print("All repositories:", len(merged))
print("Eligible repositories:", len(filtered))

filtered["band"] = pd.cut(
    filtered["pull_requests"],
    bins=[99, 499, 4999, float("inf")],
    labels=["100-499", "500-4999", "5000+"]
)
print(filtered.groupby("band", observed=True).size())

selected_groups = []

# Select ten evenly spaced repositories per historical PR-volume band.
for band in ["100-499", "500-4999", "5000+"]:
    group = filtered[filtered["band"] == band]
    group = group.sort_values(["pull_requests", "full_name"])

    if len(group) < 10:
        raise ValueError("Fewer than 10 candidates in band " + band)

    positions = []
    for i in range(10):
        positions.append(round(i * (len(group) - 1) / 9))

    selected = group.iloc[positions].copy()
    selected["selection_reason"] = "stratified_core"
    selected_groups.append(selected)

core = pd.concat(selected_groups, ignore_index=True)
print("Core selection:", len(core))

filtered["abs_gap"] = filtered["review_minus_reported_prs"].abs()
# Include the largest discrepancies, then remove overlap with the core cohort.
extra = filtered[filtered["abs_gap"] > 0].nlargest(5, "abs_gap").copy()
extra["selection_reason"] = "largest_absolute_pr_gap"

cohort = pd.concat([core, extra], ignore_index=True)
cohort = cohort.drop_duplicates("full_name", keep="first")

cohort = cohort[[
    "id",
    "full_name",
    "language",
    "band",
    "selection_reason",
    "commits",
    "pull_requests",
    "review_rows",
    "review_minus_reported_prs"
]]

print("Final cohort:", len(cohort))
print(cohort["selection_reason"].value_counts())
print(cohort.to_string(index=False))

(DATA_DIR / "reference").mkdir(parents=True, exist_ok=True)
cohort.to_csv(DATA_DIR / "reference/repository_cohort.csv", index=False)
print("Saved:", DATA_DIR / "reference/repository_cohort.csv")
