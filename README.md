# Olist E-Commerce: Delivery Performance (SQL + Power BI)

Supply chain analysis of 96k delivered orders from Olist, a Brazilian marketplace (2016–2018).
I wanted to find out how reliable deliveries are, where the delays come from and what they cost.

**Main finding:** late deliveries destroy review scores, and the delay happens in transport, not at the seller.

**Tools:** DuckDB (SQL), Power BI, DBeaver, Python (only for exporting the query results)

## Dashboard

One-page Power BI report that tells the whole story: KPIs, on-time trend with control limits,
seller vs transport time, review score by delay and on-time rate by state.

![Olist delivery dashboard](images/dashboard.png)

To explore it yourself, open `powerbi/Olist.pbip` in Power BI Desktop.

## Key findings

1. **Late = bad reviews.** On time: 4.3★. 1–5 days late: 3.0★. 6+ days late: ~1.7★.
2. **Transport is the bottleneck.** Late orders spend ~20 extra days in transport but only ~3 extra days at the seller.
3. **Spring 2018 broke down.** On-time rate was below the 2σ warning limit for 36 days (2 Apr – 7 May 2018) and below the 3σ control limit 14–24 Apr.
4. **The Northeast is the weakest region.** AL 78.6 %, MA 82.6 % on time. Some northern states look good (~97 %) only because orders arrive ~20 days early.
5. **Removing bad sellers won't fix it.** Sellers with >20 % late orders cause only ~4 % of late deliveries. With a stricter 10 % limit a third of late deliveries would go away, but so would 17.5 % of revenue.
6. **Customers rarely come back.** Only 3 % order again, and 2.2 % if orders made on the same day are counted as one.

## Recommendations

1. Fix transport first, starting with the Northeast.
2. Make delivery estimates accurate per region instead of padding them.
3. Manage slow sellers with SLAs and warnings instead of removing them.
4. Find the root cause of the spring 2018 breakdown.

## What's in the repo

| Folder | Content |
|---|---|
| `sql/00_load_data.sql` | Loads the Kaggle CSVs into DuckDB and creates helper views used by the other scripts |
| `sql/01_analysis.sql` | All analysis queries (Q1–Q9), result as a comment above each |
| `sql/02_powerbi_tables.sql` | Builds the two tables for Power BI (Parquet) |
| `scripts/export_results.py` | Runs every query in `01_analysis.sql` and saves the results to `results/` |
| `results/` | Output of every query as CSV |
| `powerbi/` | Power BI project: data model, DAX measures and report |

**SQL used:** CTEs, window functions (rolling windows, `LAG`, `ROW_NUMBER`), statistical process control,
gaps & islands, Pareto analysis, z-scores, confidence intervals, self-joins, scenario analysis.

## How to run

1. Download the [Olist dataset](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce) and put the CSVs in `data/`.
2. `duckdb olist.duckdb < sql/00_load_data.sql`
3. Run `sql/01_analysis.sql` in DBeaver or DuckDB. To save all results as CSV: `pip install -r requirements.txt` and `python scripts/export_results.py`.
4. For Power BI: run `sql/02_powerbi_tables.sql`, then open `powerbi/Olist.pbip`.
   The report reads the data from the `DataFolder` parameter (default `C:\olist\powerbi\data\`).
   If the repo is somewhere else, change it in Power BI: Transform data > Edit parameters.

## Next steps

- Add carrier and freight data to see which carriers cause the delays.
- Find out what happened in spring 2018 (volume spike, strikes, carrier change?).
- Publish the dashboard to Power BI Service so it can be viewed without Desktop.

## Notes

- "On-time" = delivered on or before the promised date. The data has no "in full" info, so this is not a full OTIF.
- Only delivered orders with a delivery date are used. 22 orders with impossible dates are left out of lead times.
- Control limits come from the rolling 30-day series, so they are indicative.
