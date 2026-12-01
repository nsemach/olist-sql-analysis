"""Build the README charts from the CSVs in results/.

Usage (from the repo root):  python scripts/make_charts.py
"""
from pathlib import Path

import matplotlib.pyplot as plt
import matplotlib.dates as mdates
import pandas as pd

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "results"
OUT = ROOT / "images"
OUT.mkdir(exist_ok=True)

# Palette (validated reference palette, light mode)
SURFACE = "#fcfcfb"
INK = "#0b0b0b"
INK_2 = "#52514e"
GRID = "#e4e3df"
BLUE = "#2a78d6"     # series 1
ORANGE = "#eb6834"   # series 2

plt.rcParams.update({
    "figure.facecolor": SURFACE, "axes.facecolor": SURFACE, "savefig.facecolor": SURFACE,
    "axes.edgecolor": GRID, "axes.labelcolor": INK_2, "text.color": INK,
    "xtick.color": INK_2, "ytick.color": INK_2, "font.size": 10,
    "axes.titlesize": 13, "axes.titleweight": "bold", "axes.titlelocation": "left",
    "axes.spines.top": False, "axes.spines.right": False,
    "axes.grid": True, "grid.color": GRID, "grid.linewidth": 0.8,
})


def res(prefix):
    return pd.read_csv(next(RES.glob(f"{prefix}_*.csv")))


def save(fig, name):
    fig.tight_layout()
    fig.savefig(OUT / name, dpi=150)
    plt.close(fig)
    print("saved", name)


# 1. Rolling on-time rate with control limits (Q1 / Q5 / Q7)
q1 = res("q1").sort_values("delivery_date")
q1["delivery_date"] = pd.to_datetime(q1["delivery_date"])
mean, sd = q1["otif_pct"].mean(), q1["otif_pct"].std()
q7 = res("q7")

fig, ax = plt.subplots(figsize=(10, 4.2))
for _, r in q7.iterrows():
    ax.axvspan(pd.to_datetime(r["period_start"]), pd.to_datetime(r["period_end"]),
               color=ORANGE, alpha=0.15, lw=0)
ax.plot(q1["delivery_date"], q1["otif_pct"], color=BLUE, lw=2)
for k, style in ((2, (0, (4, 3))), (3, "-")):
    ax.axhline(mean - k * sd, color=INK_2, lw=1, ls=style)
    ax.text(q1["delivery_date"].iloc[0], mean - k * sd - 0.4, f"LCL {k}σ = {mean - k * sd:.1f} %",
            color=INK_2, fontsize=9, va="top")
ax.annotate("2 Apr – 7 May 2018\nbelow 2σ for 36 days", xy=(pd.Timestamp("2018-04-21"), 80.6),
            xytext=(pd.Timestamp("2017-08-01"), 79.5), color=INK, fontsize=9,
            arrowprops=dict(arrowstyle="-", color=INK_2, lw=0.8))
ax.set_title("Rolling 30-day on-time delivery rate")
ax.set_ylabel("On-time rate (%)")
ax.set_ylim(77, 101)
ax.xaxis.set_major_formatter(mdates.DateFormatter("%b %Y"))
save(fig, "01_on_time_rate_control_chart.png")


# 2. Lead time: seller handling vs transport (Q2b)
q2b = res("q2b").set_index("delivery_status").loc[["on time", "late"]]
fig, ax = plt.subplots(figsize=(10, 3))
y = range(len(q2b))
h, t = q2b["avg_handling_days"], q2b["avg_transport_days"]
ax.barh(y, h, color=BLUE, height=0.55, label="Seller handling")
ax.barh(y, t, left=h + 0.15, color=ORANGE, height=0.55, label="Transport")
for i, (hv, tv) in enumerate(zip(h, t)):
    ax.text(hv / 2, i, f"{hv:.1f}", ha="center", va="center", color="white", fontsize=9, weight="bold")
    ax.text(hv + 0.15 + tv / 2, i, f"{tv:.1f}", ha="center", va="center", color="white", fontsize=9, weight="bold")
    ax.text(hv + tv + 0.6, i, f"{hv + tv:.1f} days", va="center", color=INK_2, fontsize=9)
ax.set_yticks(list(y), ["On time", "Late"])
ax.set_xlabel("Average days from purchase to delivery")
ax.set_title("Average lead time: seller handling vs transport")
ax.set_xlim(0, 38)
ax.grid(axis="y", visible=False)
ax.legend(loc="lower right", frameon=False, ncol=2)
save(fig, "02_lead_time_handling_vs_transport.png")


# 3. Review score by delay (Q3)
q3 = res("q3").sort_values("delay_bucket")
labels = [b.split(": ")[1] for b in q3["delay_bucket"]]
fig, ax = plt.subplots(figsize=(10, 4))
x = range(len(q3))
ax.bar(x, q3["avg_review"], color=BLUE, width=0.55)
ax.errorbar(x, q3["avg_review"], yerr=[q3["avg_review"] - q3["ci_lower"], q3["ci_upper"] - q3["avg_review"]],
            fmt="none", ecolor=INK, elinewidth=1, capsize=4)
for i, (v, p) in enumerate(zip(q3["avg_review"], q3["pct_1_2_stars"])):
    ax.text(i, v + 0.12, f"{v:.2f}★", ha="center", fontsize=10, weight="bold")
    ax.text(i, 0.15, f"{p:.0f} % are\n1–2 stars", ha="center", color="white", fontsize=8.5)
ax.set_xticks(list(x), labels)
ax.set_ylabel("Average review score (95 % CI)")
ax.set_ylim(0, 5)
ax.set_title("Average review score by delivery delay")
ax.grid(axis="x", visible=False)
save(fig, "03_review_score_by_delay.png")


# 4. Delivery promise buffer vs on-time rate per state (Q6)
q6 = res("q6")
fig, ax = plt.subplots(figsize=(10, 5))
size = 20 + 300 * q6["orders"] / q6["orders"].max()
ax.scatter(q6["avg_buffer_days"], q6["otif_pct"], s=size, color=BLUE, alpha=0.75,
           edgecolor=SURFACE, linewidth=1.5)
for _, r in q6.iterrows():
    offset = (5, -11) if r["state"] == "AP" else (5, 3)
    ax.annotate(r["state"], (r["avg_buffer_days"], r["otif_pct"]), xytext=offset,
                textcoords="offset points", fontsize=8, color=INK_2)
ax.set_xlabel("Average buffer: promised minus actual delivery (days)")
ax.set_ylabel("On-time rate (%)")
ax.set_title("Delivery promise buffer vs on-time rate by customer state")
ax.text(0.99, 0.02, "Bubble size = number of orders", transform=ax.transAxes,
        ha="right", fontsize=8.5, color=INK_2)
save(fig, "04_promise_buffer_by_state.png")
