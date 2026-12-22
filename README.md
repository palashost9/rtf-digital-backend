# RTF sensor readout: digital back-end with SPI register interface

Synthesizable Verilog back-end that digitizes the output of a resistance-to-frequency (RTF) gas-sensor readout and makes the result readable over SPI, verified with self-checking SystemVerilog testbenches at block and top level.

The analog RTF front end (my M.Tech thesis, TSMC 180 nm BCD) turns the sensor resistance into a square wave: **1.389 MHz at 40 kΩ down to 66.4 kHz at 1 MΩ**. This back-end measures that signal in system-clock cycles, flags a stopped oscillator, and exposes the result through an SPI register map, so a microcontroller can start a measurement and read the sensor value like on any ADI-style sensor chip.

## Architecture

```
osc_in ──► 2-FF synchronizer ──► edge detector ──► rise
(async)    (ASYNC_REG)                              │
                                                    ▼
start ──────────────────────────────────────►  FSM: IDLE → ARM → MEAS  ──► period_sum[23:0]
                                               clk_cnt, edge_cnt,      ──► done, busy
                                               idle_cnt (timeout)      ──► timeout
```

| Port | Dir | Description |
| --- | --- | --- |
| `clk`, `rst_n` | in | System clock (50 MHz in the testbench), asynchronous active-low reset |
| `start` | in | 1-cycle pulse: begin a measurement |
| `osc_in` | in | Oscillator output from the analog front end, asynchronous to `clk` |
| `period_sum` | out | Clock cycles spanned by 2^`N_AVG_LOG2` oscillator periods |
| `done` | out | 1-cycle pulse when a measurement ends |
| `busy` | out | High from `start` until `done` |
| `timeout` | out | Set if no rising edge arrives for `TIMEOUT_CYC` cycles (open or stuck sensor) |

| Parameter | Default | Meaning |
| --- | --- | --- |
| `N_AVG_LOG2` | 6 | Average over 2^6 = 64 oscillator periods |
| `CNT_W` | 24 | Counter and result width |
| `TIMEOUT_CYC` | 4096 | Longest allowed gap between rising edges (82 µs at 50 MHz) |

### Top level and SPI register map

```
analog RTF front end ──osc_in──► rtf_freq_meter ──period_sum, busy, done, timeout──► spi_regs ◄──SPI──► MCU
                                       ▲                                                │
                                       └──────────────────── start ─────────────────────┘
```

SPI mode 0, 16-bit frames, MSB first: bit 15 = R/W (1 = read), bits 14–8 = address, bits 7–0 = data.

| Address | Register | Access | Contents |
| --- | --- | --- | --- |
| 0x00 | ID | RO | 0xA5 |
| 0x01 | CTRL | WO | bit 0 = START |
| 0x02 | STATUS | RO | bit 0 BUSY, bit 1 DATA_READY, bit 2 TIMEOUT |
| 0x03 | PERIOD_0 | RO | period_sum[7:0]; reading it copies [23:8] into a shadow register |
| 0x04 | PERIOD_1 | RO | period_sum[15:8] (from the shadow) |
| 0x05 | PERIOD_2 | RO | period_sum[23:16] (from the shadow) |

SCLK, CS_N and MOSI are asynchronous to the system clock, so each goes through a 2-flop synchronizer and SCLK edges are detected in the 50 MHz domain (SCLK up to clk/8; 4 MHz in the testbench). The shadow register keeps a 3-byte read consistent even if a new measurement finishes between byte reads.

## Design decisions

- **Reciprocal counting instead of a fixed time gate.** The window opens and closes on oscillator edges, so the only error is ±1 clock cycle over the whole window. At 50 MHz with 64 periods, 66.4 kHz gives 48,193 cycles (0.002 % resolution) and 1.389 MHz gives 2,304 cycles (0.043 %). A gated counter with a 1 ms window would count only about 66 edges at 66.4 kHz (±1.5 %).
- **Measure period, not frequency.** In an RTF converter the period rises with sensor resistance, so the output code tracks resistance directly, with no hardware divider.
- **Clock-domain crossing.** `osc_in` passes through a 2-flop synchronizer before any logic uses it; a third flop gives a 1-cycle rising-edge pulse. The input's high and low times must each be at least 2 clock cycles (1.389 MHz gives 18 cycles per half period at 50 MHz).
- **Fault detection.** If the oscillator stops (open sensor, front end not started), the measurement aborts after `TIMEOUT_CYC` cycles with `timeout = 1` and `period_sum = 0`, instead of hanging.

## Verification

### Block level (`tb/tb_rtf_freq_meter.sv`)

| Test | What it checks |
| --- | --- |
| Directed | Thesis endpoints (66.4 kHz, 1.389 MHz) and 100 k, 250 k, 500 k, 1 MHz |
| Back-to-back | A new `start` right after `done` |
| Random | 25 log-uniform frequencies across the range, random phase vs `clk` (seeded) |
| Stuck low / stuck high | `timeout` after `TIMEOUT_CYC` cycles, `period_sum = 0` |
| Reset mid-measurement | Outputs reset, block works again afterwards |
| Protocol (every cycle) | `done` is a 1-cycle pulse; `busy` is low when `done` fires |

Each result must be within ±1 clock cycle of the ideal count. The testbench also reports functional coverage (4 frequency bins and 4 scenarios).

**Bug-injection check:** three bugs were injected into the RTL one at a time, and the testbench caught each of them (seed 1):

| Injected bug | Change | Checks failed |
| --- | --- | --- |
| Cycle counter off by one | `clk_cnt` starts at 0 instead of 1 | 15 / 36 |
| Wrong edge count | window closes on edge 63 instead of 64 | 33 / 36 |
| Broken edge detector | `rise = sync2 & sync3` | 35 / 36 |

### Top level over SPI (`tb/tb_rtf_readout_top.sv`)

An SPI master model controls the chip exactly as a microcontroller would: write START, poll STATUS, read the three PERIOD bytes.

| Test | What it checks |
| --- | --- |
| Register tests | ID reads 0xA5, STATUS is 0 after reset, unmapped address reads 0, write to read-only ID is ignored |
| Measurements over SPI | Thesis endpoints, 500 kHz and 8 seeded random frequencies, within ±1 cycle |
| Stuck oscillator | STATUS = 0x04 (TIMEOUT set, DATA_READY clear) |
| Shadow coherency | PERIOD_1/PERIOD_2 still return the old result after a new one arrives mid-read |

**SPI bug-injection check (seed 1):**

| Injected bug | Checks failed |
| --- | --- |
| Shadow register removed (PERIOD_1/2 read the live value) | 1 / 18 (the coherency test) |
| Read data loaded one SCLK edge late | 15 / 18 |
| START decoded at the wrong address | 13 / 18 |

## How to run

Online, with nothing installed: on [EDA Playground](https://www.edaplayground.com), choose Icarus Verilog 12 with `-g2012` in Compile Options, leave Run Options empty, and tick "Open EPWave after run".

- Top level: paste `eda_playground/design.sv` (all three RTL files in one) into the Design pane and `eda_playground/testbench.sv` into the Testbench pane.
- Block level: paste `rtl/rtf_freq_meter.v` into the Design pane and `tb/tb_rtf_freq_meter.sv` into the Testbench pane.

Local (Icarus Verilog 11+):

```bash
./run.sh 1          # both testbenches with seed 1; waveform goes to dump.vcd
gtkwave dump.vcd
```

Optional extras: `python3 scripts/check_results.py results.csv` recomputes every expected count in Python and plots the error, and `yosys -p "read_verilog rtl/rtf_freq_meter.v; synth -top rtf_freq_meter; stat"` runs a synthesis check.

## Results

Simulated on EDA Playground with Icarus Verilog 12 (seed 1):

- Top level over SPI: **18 / 18 checks passed** (worst SPI-read error 0.831 cycles)
- Block level: **36 / 36 checks passed**
- **Worst-case error: 0.950 clock cycles (0.0354 % of reading)**, inside the ±1-cycle limit; the theoretical limit at 1.389 MHz is 1 cycle in 2,304 (0.043 %)
- Functional coverage: all 4 frequency bins and all 4 scenarios hit

First test (1.389 MHz input, 50 MHz clock): `osc_in` is synchronized into `sync2`, each rising edge gives a one-cycle `rise` pulse, the first `rise` moves `state` to MEAS (2) and starts `clk_cnt`, and `edge_cnt` counts the next 63 edges before `done`.

![Waveform of the 1.389 MHz test](waveform.png)

SPI register accesses at the start of the top-level test (ID read, STATUS read, unmapped-address read, write to ID): each burst of 16 `sclk` pulses is one frame, with read data returned on `miso`.

![SPI register reads and write](spi_waveform.png)

## Limitations and next steps

- RTL simulation does not model metastability; the synchronizer's safety comes from its structure, which industry flows confirm with a CDC tool.
- Next: a runtime-selectable averaging length, two-point calibration to convert the period code into ohms, and a UVM version of the top-level testbench.
