from pathlib import Path

import pandas as pd

DATA_DIR = Path(__file__).resolve().parents[1] / "data"

# Repository metadata profile and key integrity.
repositories = pd.read_csv(DATA_DIR / "raw/filtered_DE_repositories.csv")

print("Shape:", repositories.shape)
print("Columns:", repositories.columns.tolist())
print("Data types:\n", repositories.dtypes)
print("Missing values:\n", repositories.isna().sum())
print("Duplicate rows:", repositories.duplicated().sum())
print("Unique repository IDs:", repositories["id"].nunique())
print("Unique repository names:", repositories["full_name"].nunique())
print("Duplicate IDs:", repositories["id"].duplicated().sum())
print("Duplicate names:", repositories["full_name"].duplicated().sum())

# Repository distribution by primary language, including missing values.
print("Repositories by language:")
print(repositories.groupby("language", dropna=False).size().sort_values(ascending=False))
