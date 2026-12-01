# Olist E-Commerce: Delivery Performance Analysis (SQL)

SQL analysis of ~100k orders from Olist, a Brazilian e-commerce marketplace (2016–2018).
I looked at the supply chain side: how reliable deliveries are, where the delays come from,
what a late delivery costs in customer satisfaction, and what to do about sellers who are often late.

**TL;DR:** Late deliveries kill review scores, and most of the delay happens in transport, not at the seller.
Removing bad sellers would fix only ~4 % of late orders. The bigger wins are carrier performance
and more accurate delivery estimates.

**Tools:** DuckDB, DBeaver, Python (result export), Power BI (coming soon)
**SQL:** CTEs, window functions (rolling `RANGE` windows, `LAG`, `ROW_NUMBER`), statistical process control,
gaps & islands, Pareto analysis, z-scores, confidence intervals, self-joins, scenario analysis

## Business questions

1. How stable is on-time delivery over time, and when did it break down?
2. Where do late orders lose time: at the seller or in transport?
3. How much does a late delivery hurt the review score?
4. Are delivery promises realistic or padded?
5. How concentrated are revenue and late orders across sellers?
6. Do customers come back?
7. Should high-risk sellers be removed from the platform?

## Key findings

**1. Being late hits reviews from day one.**
On-time orders average **4.29★**. Only 1–5 days late drops it to **2.99★**, and 6+ days late to **~1.7★**,
where 78 % of reviews are 1–2 stars. The 95 % confidence intervals don't overlap, so the effect is real.

**2. Transport is the bottleneck, not the seller.**
Compared with on-time orders, late orders spend ~3 more days at the seller (6.0 vs 3.0)
but **~20 more days in transport** (27.9 vs 7.9).

**3. Spring 2018 was a real breakdown.**
The rolling 30-day on-time rate was below the control limit (2σ) from **2 Apr to 7 May 2018**, 36 days in a row,
with a low of 80.5 %. In mid-April it also went below 3σ, which means a special cause, not normal variation.

**4. Delivery promises are padded, and the Northeast is unpredictable.**
On average orders arrive 9–21 days before the promised date. The North (AM, RO, AP, AC) reaches ~97 % on-time
only because of ~20-day buffers. The Northeast (AL 78.6 %, MA 82.6 %, SE 84.8 %) is the worst despite its buffers,
because delivery times vary a lot there.

**5. Late orders come from the big sellers.**
17.9 % of sellers make 80 % of revenue, and 31.2 % of sellers cause 80 % of late orders.
72 % of the sellers in the "late" group are also top revenue sellers, so lateness is mostly a volume effect.

**6. Customers almost never come back.**
Only **3.0 %** of customers (2,801 of 93,358) place a second delivered order. Of those, 37 % order again within a week.

**7. Removing risk sellers is not worth much.**
Sellers with >20 % late orders (37 sellers) make 1.7 % of revenue but cause 4.2 % of late orders.
Removing them would cost ~207k BRL, about 800 BRL per avoided late order, and fix only ~4 % of late orders.

## Recommendations

1. **Fix transport first.** Review carrier performance and routes, starting with the Northeast.
   Transport causes most of the delay.
2. **Make delivery estimates accurate per region instead of padding them.** Long buffers hide problems,
   and in the Northeast the buffer is not enough for how much delivery times vary.
3. **Manage risk sellers, don't remove them.** Use warnings, SLAs and lower search visibility for sellers
   with >20 % late orders.
4. **Find the root cause of spring 2018** (carrier problems, peak volume, system change?) so it doesn't happen again.
5. **Work on retention.** Only 3 % of customers come back. Cross-selling home decor
   (bed_bath_table + furniture_decor is the most common pair) is an easy place to start.

## Next steps

- [ ] **Power BI dashboard** on the same data: rolling on-time rate with control limits, review score by delay,
  seller handling vs transport time, and on-time rate by state.

## Repository structure

```
├── README.md
├── sql/
│   ├── 00_load_data.sql        # loads the Kaggle CSVs into DuckDB
│   └── 01_analysis.sql         # all queries (Q1–Q9), finding as a comment above each
├── results/                    # output of every query as CSV
├── scripts/
│   └── export_results.py       # re-runs all queries and refreshes results/
├── requirements.txt
└── data/                       # Kaggle CSVs (not in the repo)
```

## Queries

All queries are in [`sql/01_analysis.sql`](sql/01_analysis.sql). Their output is in [`results/`](results/).

| Query | Topic | Technique |
|-------|-------|-----------|
| Q1 | Rolling 30-day on-time rate + daily momentum | `RANGE` window, `LAG` |
| Q2 | Seller handling time vs weight-class average | z-score with `PARTITION BY` |
| Q2b | Handling vs transport time, late vs on-time | lead-time breakdown |
| Q3 | Review score by delay | 95 % confidence intervals |
| Q4 / Q4b / Q4c | Pareto: revenue vs late orders, overlap | cumulative `SUM`, `INTERSECT` |
| Q5 | Out-of-control days (3σ) | statistical process control |
| Q6 | Promise buffer and on-time rate per state | aggregation, stddev |
| Q7 | Continuous periods below the control limit (2σ) | gaps & islands |
| Q8.1 / Q8.2 | Repeat purchase rate, time to 2nd order, value change | `ROW_NUMBER`, `LAG` |
| Q8.3 | Categories bought together | self-join (market basket) |
| Q9.1 / Q9.2 | Risk sellers: impact + 10/20/30 % threshold scenarios | `CROSS JOIN` scenarios |

## Data

[Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) on Kaggle:
~100k orders from 2016–2018 in nine CSV files. The raw data is not in this repo because of its size.

## How to run

1. Download the dataset from Kaggle and put the CSVs in `data/`.
2. Create the database (from the repo root):
   ```bash
   duckdb olist.duckdb < sql/00_load_data.sql
   ```
3. Run the queries in `sql/01_analysis.sql` in DBeaver or the DuckDB CLI, or refresh all results at once:
   ```bash
   pip install -r requirements.txt
   python scripts/export_results.py
   ```

## Notes & limitations

- **"OTIF" here means on-time rate** (delivered on or before the estimated date). The data has no "in full" information.
- Delivery metrics use only delivered orders with a delivery date. Pareto revenue uses delivered orders too,
  so both sides are comparable.
- 22 orders with impossible dates (e.g. handed to the carrier before purchase) are left out of the lead-time analysis.
- Rolling windows with fewer than 100 orders (first and last weeks of the data) are left out of the control limits,
  because single orders gave 0 % / 100 % noise.
- Control limits are based on the rolling 30-day series. That series is autocorrelated, so the limits are indicative;
  a daily p-chart would be the textbook alternative.
- Orders with more than one review are counted once (lowest score).
- Q9.2 assumes the worst case: a removed seller's revenue is fully lost, not moved to other sellers.
