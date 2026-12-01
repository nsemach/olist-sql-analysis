# Olist E-Commerce: Delivery Performance & Customer Analysis (SQL)

SQL analysis of ~100k orders from Olist, a Brazilian e-commerce marketplace (2016–2018).
The focus is the supply chain: how reliable deliveries are, where the delays come from, what being late
costs in customer satisfaction, and what to do about high-risk sellers.

**Tools:** DuckDB, DBeaver, Python (result export & charts), Power BI (coming soon)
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

<!-- TODO: write the key findings here. The numbers behind each one are in results/ and in the comments in sql/01_analysis.sql. -->

_Coming soon._

## Recommendations

<!-- TODO: write the recommendations here. -->

_Coming soon._

## Charts

![Rolling 30-day on-time delivery rate with control limits](images/01_on_time_rate_control_chart.png)

![Average lead time: seller handling vs transport](images/02_lead_time_handling_vs_transport.png)

![Average review score by delivery delay](images/03_review_score_by_delay.png)

![Delivery promise buffer vs on-time rate by customer state](images/04_promise_buffer_by_state.png)

## Power BI dashboard

An interactive Power BI dashboard built on the same data is coming soon.

## Repository structure

```
├── README.md
├── sql/
│   ├── 00_load_data.sql        # loads the Kaggle CSVs into DuckDB
│   └── 01_analysis.sql         # all analysis queries (Q1–Q9), findings as comments
├── results/                    # output of every query as CSV
├── images/                     # charts used in this README
├── scripts/
│   ├── export_results.py       # re-runs all queries and refreshes results/
│   └── make_charts.py          # builds the charts in images/ from results/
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
   python scripts/make_charts.py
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
