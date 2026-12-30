import numpy as np
import pandas as pd
import statsmodels.api as sm
import statsmodels.formula.api as smf

# Load the table and prepare the columns
df = pd.read_csv("firm_model.csv")
df["avg_pct_non_us"] = df["avg_pct_non_us"].clip(0, 100)
for col in ["total_assets", "n_funds", "total_owners", "n_feeders"]:
    df["log_" + col] = np.log1p(df[col])

numbers = ["log_total_assets", "log_n_funds", "log_total_owners", "log_n_feeders",
           "firm_n_admins", "n_fund_types", "avg_pct_non_us"]
df = df.dropna(subset=numbers + ["grew", "shrank", "firm_switch_rate"])

# Split into earlier and later years, fit model
early = df["filing_year"] <= 2019
average, spread = df.loc[early, numbers].mean(), df.loc[early, numbers].std()
df[numbers] = (df[numbers] - average) / spread
train, test = df[early].copy(), df[~early].copy()

formula = "firm_switch_rate ~ grew + shrank + " + " + ".join(numbers) + " + grew:log_total_assets"

def fit(data, f):
    return smf.glm(f, data=data, family=sm.families.Binomial()).fit(
        cov_type="cluster", cov_kwds={"groups": data["firm_id"]})

results = {}
for name, data in [("early", train), ("later", test)]:
    m = fit(data, formula + " + C(filing_year)")
    results[name + "_odds"] = np.exp(m.params)
    results[name + "_p"] = m.pvalues
table = pd.DataFrame(results).loc[["grew", "shrank"] + numbers + ["grew:log_total_assets"]]
print(table.round(3))

# Test model
test["predicted"] = fit(train, formula).predict(test)
test["risk_group"] = pd.qcut(test["predicted"].rank(method="first"), 5, labels=[1, 2, 3, 4, 5])
print((100 * test.groupby("risk_group", observed=True)["firm_switch_rate"].mean()).round(2))