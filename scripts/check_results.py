"""Independent Python reference model for rtf_freq_meter.

Reads results.csv written by the testbench, recomputes the ideal cycle count
for every measured frequency, and checks the RTL result against it. Optionally
plots measurement error against frequency (needs matplotlib).

Usage:  python3 scripts/check_results.py [results.csv]
"""
import csv
import sys

CLK_HZ = 50e6        # system clock used in the testbench
N_AVG = 64           # oscillator periods per measurement (2**N_AVG_LOG2)
TOL = 1.01           # +/-1 clock-cycle quantization limit
FAULT_TAGS = {"stuck_low", "stuck_high", "reset_abort"}


def main(path):
    rows = list(csv.DictReader(open(path)))
    freqs, errors, failures = [], [], 0

    for row in rows:
        measured = int(row["measured_cycles"])
        if row["tag"] in FAULT_TAGS:
            if measured != 0 or row["result"] != "PASS":
                failures += 1
                print(f"FAIL {row['tag']}: measured = {measured}")
            continue

        f_hz = float(row["f_hz"])
        ideal = N_AVG * CLK_HZ / f_hz        # golden model
        error = measured - ideal
        if abs(error) >= TOL:
            failures += 1
            print(f"FAIL {row['tag']} f = {f_hz:.1f} Hz: ideal {ideal:.2f}, RTL {measured}")
        freqs.append(f_hz)
        errors.append(error)

    worst = max(abs(e) for e in errors)
    worst_rel = max(abs(e) / (N_AVG * CLK_HZ / f) * 100 for e, f in zip(errors, freqs))
    print(f"{len(rows)} results checked, {failures} failure(s); "
          f"worst error {worst:.3f} cycles = {worst_rel:.4f} % of reading")

    try:
        import matplotlib.pyplot as plt
    except ImportError:
        return failures

    fig, ax = plt.subplots(figsize=(6.4, 3.6))
    ax.axhspan(-1, 1, color="0.92", label="±1 clock-cycle limit")
    ax.scatter([f / 1e3 for f in freqs], errors, s=18, color="#1f5aa6", label="RTL result")
    ax.set_xscale("log")
    ax.set_ylim(-1.5, 1.5)
    ax.set_xlabel("Oscillator frequency (kHz)")
    ax.set_ylabel("Error vs ideal (clock cycles)")
    ax.set_title("Every measurement within ±1 cycle over 66.4 kHz–1.389 MHz")
    ax.legend(loc="lower left", frameon=False, fontsize=8)
    fig.tight_layout()
    fig.savefig("error_vs_frequency.png", dpi=150)
    print("saved error_vs_frequency.png")
    return failures


if __name__ == "__main__":
    sys.exit(1 if main(sys.argv[1] if len(sys.argv) > 1 else "results.csv") else 0)
