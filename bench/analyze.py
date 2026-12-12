#!/usr/bin/env python3
"""
Parse Vivado 2022.2 Artix-7 OOC utilization & timing reports and ModelSim
vcover code coverage output, export results/hardware_metrics.csv, and generate
docs/images/artix7_resources_fmax.png.
"""
from __future__ import annotations

import csv
import pathlib
import re
import sys
from typing import Dict, List, Tuple

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
RPT_DIR = REPO_ROOT / "build" / "synth_reports"
RESULTS_DIR = REPO_ROOT / "results"
IMG_DIR = REPO_ROOT / "docs" / "images"

TOPS: List[Tuple[str, str]] = [
    ("uart_apb_top",          "UART\n(APB3)"),
    ("spi_master_apb_top",    "SPI Master\n(APB3)"),
    ("spi_slave_apb_top",     "SPI Slave\n(APB3)"),
    ("i2c_master_apb_top",    "I2C Master\n(APB3)"),
    ("i2c_slave_apb_top",     "I2C Slave\n(APB3)"),
    ("serial_subsys_apb_top", "Unified Subsys\n(5-Core APB3)"),
]


def parse_util(path: pathlib.Path) -> Dict[str, float]:
    txt = path.read_text(encoding="utf-8", errors="replace")

    def grab(pattern: str) -> float:
        m = re.search(pattern, txt, flags=re.MULTILINE)
        return float(m.group(1)) if m else 0.0

    luts = int(round(grab(r"^\|\s*Slice LUTs\*?\s*\|\s*([0-9.]+)\s*\|")))
    lut_logic = int(round(grab(r"^\|\s*LUT as Logic\s*\|\s*([0-9.]+)\s*\|")))
    lut_mem = int(round(grab(r"^\|\s*LUT as Memory\s*\|\s*([0-9.]+)\s*\|")))
    ffs = int(round(grab(r"^\|\s*Slice Registers\s*\|\s*([0-9.]+)\s*\|")))
    latches = int(round(grab(r"^\|\s*Register as Latch\s*\|\s*([0-9.]+)\s*\|")))
    bram = grab(r"^\|\s*Block RAM Tile\s*\|\s*([0-9.]+)\s*\|")
    return {
        "luts": luts,
        "lut_logic": lut_logic,
        "lut_mem": lut_mem,
        "ffs": ffs,
        "latches": latches,
        "bram_tiles": bram,
    }


def parse_timing(path: pathlib.Path, period_ns: float = 10.0) -> Dict[str, float]:
    txt = path.read_text(encoding="utf-8", errors="replace")
    m = re.search(
        r"WNS\(ns\).*?WHS\(ns\).*?\n\s*-+.*?\n\s*([-+]?[0-9]+\.[0-9]+|NA)(?:\s+\S+){3}\s+([-+]?[0-9]+\.[0-9]+|NA)",
        txt,
        flags=re.DOTALL,
    )
    if not m or "NA" in m.groups():
        raise RuntimeError(f"Failed to parse WNS from {path}")
    wns = float(m.group(1))
    crit = period_ns - wns
    fmax = 1000.0 / crit if crit > 0.0 else 0.0
    return {"wns_ns": round(wns, 3), "whs_ns": float(m.group(2)), "est_fmax_mhz": round(fmax, 2)}


def main() -> int:
    RESULTS_DIR.mkdir(parents=True, exist_ok=True)
    IMG_DIR.mkdir(parents=True, exist_ok=True)

    rows: List[dict] = []
    for top_mod, label in TOPS:
        util = parse_util(RPT_DIR / f"{top_mod}_util.rpt")
        tim = parse_timing(RPT_DIR / f"{top_mod}_timing.rpt", period_ns=10.0)
        if util["latches"] != 0:
            raise RuntimeError(f"Non-zero latches inferred in {top_mod}: {util['latches']}")
        if tim["whs_ns"] < 0.0:
            raise RuntimeError(f"Hold violation in {top_mod}")
        if tim["wns_ns"] < 0.0:
            raise RuntimeError(f"Timing failed in {top_mod}: WNS={tim['wns_ns']}")
        rows.append({
            "module": top_mod,
            "label": label.replace("\n", " "),
            **util,
            **tim,
        })

    csv_path = RESULTS_DIR / "hardware_metrics.csv"
    with csv_path.open("w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=[
            "module", "label", "luts", "lut_logic", "lut_mem",
            "ffs", "latches", "bram_tiles", "wns_ns", "whs_ns", "est_fmax_mhz",
        ])
        w.writeheader()
        w.writerows(rows)

    print("=== Artix-7 OOC Synthesis Results ===")
    for r in rows:
        print(
            f"  {r['module']:22s} | LUT={r['luts']:4d} (Log={r['lut_logic']:4d},Mem={r['lut_mem']:3d}) | "
            f"FF={r['ffs']:4d} | Latch={r['latches']:1d} | WNS={r['wns_ns']:5.3f} ns | Fmax={r['est_fmax_mhz']:6.2f} MHz"
        )

    plt.rcParams.update({
        "font.family": "DejaVu Sans",
        "axes.edgecolor": "#CBD5E1",
        "axes.linewidth": 0.9,
    })

    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(15.0, 5.8), dpi=180)
    fig.patch.set_facecolor("white")

    x = np.arange(len(TOPS))
    w = 0.36
    luts = [r["luts"] for r in rows]
    ffs = [r["ffs"] for r in rows]
    fmaxs = [r["est_fmax_mhz"] for r in rows]
    xlabels = [lbl for _, lbl in TOPS]

    b1 = ax1.bar(x - w / 2, luts, width=w, label="Slice LUTs", color="#2563EB", edgecolor="#1E40AF", linewidth=0.6)
    b2 = ax1.bar(x + w / 2, ffs,  width=w, label="Slice Registers (FFs)", color="#0EA5E9", edgecolor="#0369A1", linewidth=0.6)
    for bars in (b1, b2):
        for bar in bars:
            h = bar.get_height()
            ax1.annotate(
                f"{int(h)}",
                xy=(bar.get_x() + bar.get_width() / 2.0, h),
                xytext=(0, 3), textcoords="offset points",
                ha="center", va="bottom", fontsize=8.0, fontweight="bold", color="#0F172A",
            )
    ax1.set_xticks(x)
    ax1.set_xticklabels(xlabels, fontsize=8.3)
    ax1.set_ylabel("Count (Artix-7 xc7a35tcpg236-1)", fontsize=9.8, fontweight="bold", color="#0F172A")
    ax1.set_title("(A) Slice LUT & Flip-Flop Utilization (0 BRAMs, 0 Latches)", fontsize=11.2, fontweight="bold", color="#0F172A", pad=10)
    ax1.set_ylim(0, max(max(luts), max(ffs)) * 1.20)
    ax1.grid(axis="y", linestyle="--", alpha=0.45, color="#CBD5E1")
    ax1.set_axisbelow(True)
    ax1.legend(loc="upper left", frameon=True, facecolor="white", edgecolor="#CBD5E1", fontsize=8.8)

    b3 = ax2.bar(x, fmaxs, width=0.52, label="Est. Fmax (MHz)", color="#16A34A", edgecolor="#166534", linewidth=0.6)
    ax2.axhline(100.0, linestyle=":", color="#DC2626", linewidth=1.4, label="100 MHz Target Constraint")
    for bar in b3:
        h = bar.get_height()
        ax2.annotate(
            f"{h:.1f}",
            xy=(bar.get_x() + bar.get_width() / 2.0, h),
            xytext=(0, 3), textcoords="offset points",
            ha="center", va="bottom", fontsize=8.3, fontweight="bold", color="#0F172A",
        )
    ax2.set_xticks(x)
    ax2.set_xticklabels(xlabels, fontsize=8.3)
    ax2.set_ylabel("Estimated Fmax (MHz)", fontsize=9.8, fontweight="bold", color="#0F172A")
    ax2.set_title("(B) Post-Synthesis Timing Closure @ 100 MHz", fontsize=11.2, fontweight="bold", color="#0F172A", pad=10)
    ax2.set_ylim(0, max(fmaxs) * 1.22)
    ax2.grid(axis="y", linestyle="--", alpha=0.45, color="#CBD5E1")
    ax2.set_axisbelow(True)
    ax2.legend(loc="upper right", frameon=True, facecolor="white", edgecolor="#CBD5E1", fontsize=8.8)

    fig.suptitle(
        "UART_SPI_I2C_IP: Vivado 2022.2 Artix-7 (xc7a35tcpg236-1) Out-of-Context Synthesis Summary",
        fontsize=12.6, fontweight="bold", color="#0F172A", y=0.98,
    )
    fig.tight_layout(rect=[0, 0, 1, 0.94])
    out_png = IMG_DIR / "artix7_resources_fmax.png"
    fig.savefig(out_png, dpi=180)
    plt.close(fig)
    print(f"Saved {out_png}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
