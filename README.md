# When Do Fund Managers Outgrow Their Back Office?

Smaller fund managers that recently added funds switch administrators nearly twice as often as larger managers that didn't: 6.6% a year, compared with 3.4%.

## Data
SEC Form ADV filings, 2011–2024: 252,501 yearly fund comparisons and 11,558 switches. Download Part 1 and Part 2 from https://www.sec.gov/foia-services/frequently-requested-documents/form-adv-data

`IA_ADV_Base_A_20111105_20241231.csv` → `filing-firm.csv`

`IA_Schedule_D_7B1_20111105_20241231.csv` → `fund-filing.csv`

`IA_Schedule_D_7B1A26_20111105_20241231.csv` → `admin-fund.csv`

`admin_names_final.csv` gives each administrator one consistent name

`admin_mergers.csv` lists administrator mergers, so they aren't counted as switches

## Tools
- **SQL (DuckDB):** cleaning and analysis
- **Python:** logistic regression

## How to run it
1. Put the SEC files in this folder as `filing-firm.csv`, `fund-filing.csv` and `admin-fund.csv`
2. Run `01_clean_data.sql`
3. Run `02_analysis.sql`
4. Run `model.py`

## Limits
- Some administrator mergers are still counted as switches. In a hand check of 20 switches, 17 were real.
- The results show what tends to come before a switch, not what causes it.
