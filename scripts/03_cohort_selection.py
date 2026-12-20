from pathlib import Path

import pandas as pd

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

repositories = pd.read_csv(DATA_DIR / "raw/filtered_DE_repositories.csv")
metrics = pd.read_csv(DATA_DIR / "raw/DE_repo_metrics.csv")

merged = repositories.merge(metrics, on="full_name", how="inner", validate="one_to_one")

merged["created_at"] = pd.to_datetime(merged["created_at"], utc=True)
merged["pushed_at"] = pd.to_datetime(merged["pushed_at"], utc=True)

print("Created min:", merged["created_at"].min())
print("Created max:", merged["created_at"].max())

print(merged.groupby(merged["created_at"].dt.year).size())

created_2024 = merged[merged["created_at"].dt.year == 2024]
print("Created in 2024:", len(created_2024))

pushed_2025 = merged[merged["pushed_at"].dt.year == 2025]
print("Last push in 2025:", len(pushed_2025))

# Preliminary eligibility before review-source coverage is applied.
filtered = merged[
    (merged["commits"] >= 100) &
    (merged["pull_requests"] >= 100) &
    (merged["archived"] == False) &
    (merged["disabled"] == False) &
    (merged["created_at"] < "2024-01-01") &
    (merged["pushed_at"] >= "2025-01-01")
]

print("Before filtering:", len(merged))
print("After filtering:", len(filtered))
