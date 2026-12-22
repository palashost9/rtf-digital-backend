#!/usr/bin/env bash
# Compile, simulate and check rtf_freq_meter.
# Usage: ./run.sh [seed]          e.g. ./run.sh 7
# Needs Icarus Verilog 11+ (iverilog, vvp); Python 3 for the reference check.
set -e
SEED=${1:-1}
iverilog -g2012 -Wall -o sim rtl/rtf_freq_meter.v tb/tb_rtf_freq_meter.sv
vvp -n sim +seed="$SEED"
python3 scripts/check_results.py results.csv
echo "Waveform of the first test: dump.vcd (open with GTKWave)"
