# Olist E-Commerce: Delivery Performance & Customer Analysis (SQL)

SQL analysis of ~100k orders from Olist, a Brazilian e-commerce marketplace (2016–2018).
The focus is the supply chain: how reliable deliveries are, where the delays come from, what being late
costs in customer satisfaction, and what to do about high-risk sellers.

**Tools:** DuckDB, DBeaver, Python (result export)
**Techniques:** CTEs, window functions (rolling `RANGE` windows, `LAG`, `ROW_NUMBER`), statistical process
control, gaps & islands, Pareto analysis, z-scores, confidence intervals, self-joins, scenario/sensitivity analysis

## Business questions

1. How stable is on-time delivery over time, and when did it break down?
2. Where do late orders lose time: with the seller or in transport?
3. How much does a late delivery hurt the review score?
4. Are delivery promises realistic, or padded?
5. How concentrated are revenue and late deliveries across sellers?
6. Do customers come back?
7. Should high-risk sellers be removed from the platform?

## Key findings

| # | Finding |
|---|---------|
| 1 | **Late delivery is the main driver of bad reviews.** On-time orders average **4.29★**. Just 1–5 days late drops it to **2.99★**, and 6+ days late to **~1.7★** (78 % of these reviews are 1–2 stars). The 95 % confidence intervals don't overlap. |
| 2 | **Transport is the bottleneck, not sellers.** Late orders spend ~3 extra days with the seller (6.0 vs 3.0) but **~20 extra days in transport** (27.9 vs 7.9). |
| 3 | **Spring 2018 was a real process breakdown.** The 30-day rolling on-time rate fell below the 2σ control limit from **2 Apr to 7 May 2018** (36 days, low of 80.5 %), and below 3σ on 14–24 Apr. |
| 4 | **Promises are padded, and the Northeast is unpredictable.** Orders arrive 9–21 days before the promised date on average. The North hits ~97 % on-time only thanks to ~20-day buffers. The Northeast (AL 78.6 %, MA 82.6 %) is worst despite buffers, because delivery times vary a lot. |
| 5 | **Revenue follows 80/20; lateness is spread wider.** 17.9 % of sellers make 80 % of revenue, while 31.2 % cause 80 % of late orders. 72 % of the "late" group are also top revenue sellers, so lateness is mostly a volume effect. |
| 6 | **Retention is very weak.** Only **3.0 %** of customers (2,801 of 93,358) place a second delivered order. 37 % of those come back within a week. |
| 7 | **Removing risk sellers is not worth much.** Sellers with >20 % late orders (37 sellers) make 1.7 % of revenue but cause 4.2 % of late orders. Removing them costs ~207k BRL (~800 BRL per avoided late order) and fixes only ~4 % of lateness. |

## Recommendations

1. **Fix transport first.** Review carrier performance and routing, especially for Northeast routes, since transport drives most of the delay.
2. **Make delivery estimates more accurate per region**, rather than padding them. Long buffers hide problems and may cost conversions at checkout.
3. **Manage risk sellers instead of removing them:** warnings, SLAs and lower search visibility at a 20 % late-order threshold.
4. **Investigate spring 2018** (carrier strike, peak volume, system change?) to prevent it from happening again.
5. **Work on retention**: only 3 % of customers return. Cross-sell home decor bundles (bed_bath_table + furniture_decor is the top pair).

## Repository structure

```
├── README.md
├── sql/
│   ├── 00_load_data.sql        # loads the Kaggle CSVs into DuckDB
│   └── 01_analysis.sql         # all analysis queries (Q1–Q9), findings as comments
├── results/                    # output of every query as CSV
├── scripts/
│   └── export_results.py       # re-runs all queries and refreshes results/
├── requirements.txt
└── data/                       # Kaggle CSVs (not in the repo, see below)
```

## Queries

All queries are in [`sql/01_analysis.sql`](sql/01_analysis.sql), each with its finding as a comment above it.
The output of each query is in [`results/`](results/).

| Query | Topic | Technique |
|-------|-------|-----------|
| Q1 | Rolling 30-day on-time rate + daily momentum | `RANGE` window, `LAG` |
| Q2 | Seller handling time vs weight-class average | z-score with `PARTITION BY` |
| Q2b | Handling vs transport time, late vs on-time | lead-time decomposition |
| Q3 | Review score by delay bucket | 95 % confidence intervals |
| Q4 / Q4b / Q4c | Pareto: revenue vs late orders, overlap | cumulative `SUM`, `INTERSECT` |
| Q5 | Out-of-control days (3σ) | statistical process control |
| Q6 | Delivery promise buffer and on-time rate per state | aggregation, stddev |
| Q7 | Continuous periods below the control limit (2σ) | gaps & islands |
| Q8.1 / Q8.2 | Repeat purchase rate, time to 2nd order, value change | `ROW_NUMBER`, `LAG` |
| Q8.3 | Categories bought together | self-join market basket |
| Q9.1 / Q9.2 | Risk sellers: impact + 10/20/30 % threshold scenarios | `CROSS JOIN` scenarios |

## Data

[Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) (Kaggle),
~100k orders from 2016–2018 in nine CSV files. The raw data is not included in this repo because of its size.

## How to run

1. Download the dataset from Kaggle and put the CSVs in `data/`.
2. Create the database and load the data (from the repo root):
   ```bash
   duckdb olist.duckdb < sql/00_load_data.sql
   ```
3. Run the queries in `sql/01_analysis.sql` in DBeaver or the DuckDB CLI, or refresh all results at once:
   ```bash
   pip install -r requirements.txt
   python scripts/export_results.py
   ```

## Notes & limitations

- **"OTIF" = on-time rate** (delivered on or before the estimated date). The data has no "in full" information.
- Delivery metrics use only orders with status `delivered` and a delivery date. Revenue in the Pareto analysis
  also uses delivered orders only, so both sides are comparable.
- 22 orders with impossible dates (e.g. handed to the carrier before purchase) are excluded from lead-time analysis.
- Rolling windows with fewer than 100 orders (the first and last weeks of the data) are excluded from
  control-limit calculations, because single orders created 0 % / 100 % noise.
- The control limits come from the rolling 30-day series. That series is autocorrelated, so the limits are
  indicative; a daily p-chart would be the textbook alternative.
- Some orders have more than one review; they are collapsed to one review per order (lowest score).
- Q9.2 assumes the worst case: a removed seller's revenue is fully lost, not moved to other sellers.
