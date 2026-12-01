"""Run every query in sql/01_analysis.sql and save each result to results/<query>.csv.

Usage (from the repo root):  python scripts/export_results.py [path/to/olist.duckdb]
"""
import re
import sys
from pathlib import Path

import duckdb

ROOT = Path(__file__).resolve().parent.parent
DB = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "olist.duckdb"
SQL = (ROOT / "sql" / "01_analysis.sql").read_text(encoding="utf-8")
OUT = ROOT / "results"
OUT.mkdir(exist_ok=True)

# Split on query headers like "-- Q4b — Title" or "-- Q8.1 — Title"
header = re.compile(r"^-- (Q[\d.]+[a-z]?) — (.+)$", re.MULTILINE)
matches = list(header.finditer(SQL))

con = duckdb.connect(str(DB), read_only=True)
for i, m in enumerate(matches):
    end = matches[i + 1].start() if i + 1 < len(matches) else len(SQL)
    block = SQL[m.start():end]
    statements = [s for s in duckdb.extract_statements(block)]
    if not statements:  # section header without a query (e.g. Q9)
        continue
    qid, title = m.group(1), m.group(2)
    slug = re.sub(r"[^a-z0-9]+", "_", title.lower()).strip("_")[:50]
    path = OUT / f"{qid.lower().replace('.', '_')}_{slug}.csv"
    con.execute(statements[-1].query).df().to_csv(path, index=False)
    print(f"{qid:6} -> {path.relative_to(ROOT)}")
