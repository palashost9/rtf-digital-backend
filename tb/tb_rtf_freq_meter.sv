// =============================================================================
// tb_rtf_freq_meter.sv
// Self-checking testbench for rtf_freq_meter.
//
//  * Models the RTF oscillator as a square wave started at a random phase
//    relative to clk, so the DUT input is truly asynchronous.
//  * Directed tests: the thesis endpoints (66.4 kHz at 1 MOhm, 1.389 MHz at
//    40 kOhm) and four frequencies in between, plus a back-to-back run.
//  * Random tests: log-uniform frequencies over the full range (seeded).
//  * Fault tests: oscillator stuck low, stuck high, reset mid-measurement.
//  * Checks each result against the ideal count (+/-1 clk), checks the
//    done/busy protocol every cycle, tracks functional coverage, and writes
//    results.csv for the Python reference check (scripts/check_results.py).
//
// Run:  iverilog -g2012 -o sim rtl/rtf_freq_meter.v tb/tb_rtf_freq_meter.sv
//       vvp sim +seed=1        (waveform of the first test goes to dump.vcd; +novcd turns it off)
// =============================================================================
`timescale 1ns/1ps

module tb_rtf_freq_meter;

  // ------------------------------- configuration ----------------------------
  localparam real CLK_HZ      = 50.0e6;
  localparam real T_CLK_NS    = 1.0e9 / CLK_HZ;    // 20 ns
  localparam int  N_AVG_LOG2  = 6;
  localparam int  N_AVG       = 1 << N_AVG_LOG2;   // 64 periods per measurement
  localparam int  TIMEOUT_CYC = 4096;
  localparam real F_MIN       = 66.4e3;            // RTF output at 1 MOhm
  localparam real F_MAX       = 1.389e6;           // RTF output at 40 kOhm
  localparam real TOL         = 1.01;              // +/-1 clk quantization (+ 1 ps rounding)
  localparam int  N_RANDOM    = 25;

  // ------------------------------- DUT --------------------------------------
  logic        clk   = 1'b0;
  logic        rst_n = 1'b0;
  logic        start = 1'b0;
  logic        osc   = 1'b0;
  logic [23:0] period_sum;
  logic        done, busy, timeout;

  rtf_freq_meter #(
    .N_AVG_LOG2 (N_AVG_LOG2),
    .CNT_W      (24),
    .TIMEOUT_CYC(TIMEOUT_CYC)
  ) dut (
    .clk       (clk),
    .rst_n     (rst_n),
    .start     (start),
    .osc_in    (osc),
    .period_sum(period_sum),
    .done      (done),
    .busy      (busy),
    .timeout   (timeout)
  );

  always #(T_CLK_NS / 2.0) clk = ~clk;

  // ------------------------- RTF oscillator model ---------------------------
  real half_ns = 1000.0;   // half period of the modelled oscillator
  bit  osc_en  = 1'b0;

  always begin
    if (osc_en) begin
      #(half_ns);
      osc = ~osc;
    end else begin
      @(osc_en);
    end
  end

  // ------------------------------ bookkeeping -------------------------------
  int  seed      = 1;
  int  fd;
  int  n_checks  = 0;
  int  n_fail    = 0;
  real worst_err = 0.0;    // worst |error| in clk cycles
  real worst_rel = 0.0;    // worst |error| as % of reading
  real f;

  // functional coverage: four frequency bins + four scenarios
  int  cov_freq [0:3];     // [66.4k,100k) [100k,300k) [300k,1M) [1M,1.389M]
  bit  cov_stuck_low   = 1'b0;
  bit  cov_stuck_high  = 1'b0;
  bit  cov_reset_abort = 1'b0;
  bit  cov_back2back   = 1'b0;

  // ------------------- protocol checks, every clock cycle -------------------
  logic done_q = 1'b0;
  always @(negedge clk) begin
    if (rst_n) begin
      if (done && done_q) begin
        $display("ERROR %0t ns: done held high for more than one cycle", $time);
        n_fail++;
      end
      if (done && busy) begin
        $display("ERROR %0t ns: busy still high in the done cycle", $time);
        n_fail++;
      end
    end
    done_q <= done;
  end

  // -------------------------------- helpers ---------------------------------
  function automatic real rand01();     // uniform in [0, 1), from the seed
    int r;
    r = $random(seed);
    r = r & 32'h7fff_ffff;
    return (r % 1000000) / 1000000.0;
  endfunction

  task automatic pulse_start();         // drive on negedge: no race with the DUT
    @(negedge clk) start = 1'b1;
    @(negedge clk) start = 1'b0;
  endtask

  task automatic wait_done(input int max_cycles, output bit seen, output int cycles);
    seen   = 1'b0;
    cycles = 0;
    while (!seen && cycles < max_cycles) begin
      @(negedge clk);
      cycles++;
      if (done) seen = 1'b1;
    end
  endtask

  task automatic set_osc(input real f_hz);   // retune with a random phase
    real period_ns;
    period_ns = 1.0e9 / f_hz;
    osc_en = 1'b0;
    #(2.0 * half_ns + 1.0);                  // let the old half period finish
    half_ns = period_ns / 2.0;
    #(rand01() * period_ns);                 // random phase w.r.t. clk
    osc_en = 1'b1;
    #(2.5 * period_ns);
  endtask

  // ------------- one measurement, checked against the ideal count -----------
  task automatic measure(input real f_hz, input string tag, input bit retune);
    bit  seen, pass;
    int  cycles;
    real exp_cnt, err, abs_err, abs_rel;

    if (retune) set_osc(f_hz);
    pulse_start();
    wait_done(N_AVG * $rtoi(CLK_HZ / f_hz) + 4 * TIMEOUT_CYC, seen, cycles);

    exp_cnt = N_AVG * (CLK_HZ / f_hz);      // ideal cycles over N_AVG periods
    err     = period_sum - exp_cnt;
    abs_err = (err < 0.0) ? -err : err;
    abs_rel = 100.0 * abs_err / exp_cnt;
    pass    = seen && !timeout && (abs_err < TOL);

    n_checks++;
    if (pass) begin
      if (abs_err > worst_err) worst_err = abs_err;
      if (abs_rel > worst_rel) worst_rel = abs_rel;
      $display("PASS  %s  f = %.1f Hz  expected = %.2f  measured = %0d  error = %.3f cycles (%.4f %%)",
               tag, f_hz, exp_cnt, period_sum, err, abs_rel);
    end else begin
      n_fail++;
      $display("FAIL  %s  f = %.1f Hz  expected = %.2f  measured = %0d  error = %.3f  done_seen = %0d  timeout = %0d",
               tag, f_hz, exp_cnt, period_sum, err, seen, timeout);
    end

    if      (f_hz < 100.0e3) cov_freq[0]++;
    else if (f_hz < 300.0e3) cov_freq[1]++;
    else if (f_hz < 1.0e6)   cov_freq[2]++;
    else                     cov_freq[3]++;

    $fdisplay(fd, "%s,%.3f,%.4f,%0d,%.4f,%s", tag, f_hz, exp_cnt, period_sum, err,
              pass ? "PASS" : "FAIL");
  endtask

  // ------------------- fault: oscillator stuck low or high ------------------
  task automatic stuck_test(input bit level, input string tag);
    bit seen, pass;
    int cycles;

    osc_en = 1'b0;
    #(2.0 * half_ns + 1.0);
    if (level) force osc = 1'b1;
    else       force osc = 1'b0;
    #(200.0);                                // let the synchronizer settle
    pulse_start();
    wait_done(TIMEOUT_CYC + 50, seen, cycles);

    pass = seen && timeout && (period_sum == 0) &&
           (cycles >= TIMEOUT_CYC - 2) && (cycles <= TIMEOUT_CYC + 5);
    n_checks++;
    if (pass)
      $display("PASS  %s  timeout flagged after %0d cycles, period_sum = 0", tag, cycles);
    else begin
      n_fail++;
      $display("FAIL  %s  done_seen = %0d  timeout = %0d  period_sum = %0d  cycles = %0d",
               tag, seen, timeout, period_sum, cycles);
    end
    $fdisplay(fd, "%s,0,0,%0d,0,%s", tag, period_sum, pass ? "PASS" : "FAIL");
    release osc;
  endtask

  // ---------------- fault: reset in the middle of a measurement -------------
  task automatic reset_abort_test();
    bit pass;

    set_osc(F_MIN);
    pulse_start();
    repeat (5000) @(negedge clk);            // window is ~48k cycles at 66.4 kHz
    pass = busy;
    rst_n = 1'b0;
    repeat (3) @(negedge clk);
    pass = pass && !busy && !done && !timeout && (period_sum == 0);
    rst_n = 1'b1;
    repeat (3) @(negedge clk);

    n_checks++;
    if (pass) $display("PASS  reset_abort  busy cleared and outputs reset mid-measurement");
    else begin
      n_fail++;
      $display("FAIL  reset_abort  busy = %0d  done = %0d  timeout = %0d  period_sum = %0d",
               busy, done, timeout, period_sum);
    end
    $fdisplay(fd, "reset_abort,0,0,%0d,0,%s", period_sum, pass ? "PASS" : "FAIL");

    measure(F_MIN, "after_reset", 1'b0);     // the block must work again
  endtask

  // ------------------------------- test sequence ----------------------------
  initial begin
    int hits;

    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$test$plusargs("novcd")) begin   // waveform on by default
      $dumpfile("dump.vcd");
      $dumpvars(0, tb_rtf_freq_meter);
    end

    fd = $fopen("results.csv", "w");
    $fdisplay(fd, "tag,f_hz,expected_cycles,measured_cycles,error_cycles,result");
    $display("rtf_freq_meter testbench: clk = %.1f MHz, N_AVG = %0d, timeout = %0d cycles, seed = %0d",
             CLK_HZ / 1.0e6, N_AVG, TIMEOUT_CYC, seed);

    for (int b = 0; b < 4; b++) cov_freq[b] = 0;
    rst_n = 1'b0;
    repeat (5) @(negedge clk);
    rst_n = 1'b1;
    repeat (5) @(negedge clk);

    // 1) directed: thesis endpoints and points in between
    measure(F_MAX,   "directed", 1'b1);
    if (!$test$plusargs("novcd")) $dumpoff;     // keep the waveform file small
    measure(F_MIN,   "directed", 1'b1);
    measure(100.0e3, "directed", 1'b1);
    measure(250.0e3, "directed", 1'b1);
    measure(500.0e3, "directed", 1'b1);
    measure(1.0e6,   "directed", 1'b1);

    // 2) back-to-back: start again right after done, same oscillator
    measure(1.0e6, "back2back", 1'b0);
    cov_back2back = 1'b1;

    // 3) random frequencies, log-uniform over the full range
    for (int i = 0; i < N_RANDOM; i++) begin
      f = F_MIN * ((F_MAX / F_MIN) ** rand01());
      measure(f, "random", 1'b1);
    end

    // 4) faults
    stuck_test(1'b0, "stuck_low");   cov_stuck_low   = 1'b1;
    stuck_test(1'b1, "stuck_high");  cov_stuck_high  = 1'b1;
    reset_abort_test();              cov_reset_abort = 1'b1;

    // ------------------------------- summary --------------------------------
    hits = (cov_freq[0] > 0) + (cov_freq[1] > 0) + (cov_freq[2] > 0) + (cov_freq[3] > 0)
         + cov_stuck_low + cov_stuck_high + cov_reset_abort + cov_back2back;
    $display("Functional coverage: frequency bins %0d / %0d / %0d / %0d, scenario bins hit %0d of 8",
             cov_freq[0], cov_freq[1], cov_freq[2], cov_freq[3], hits);

    if (n_fail == 0)
      $display("RESULT: ALL %0d CHECKS PASSED (worst error %.3f cycles = %.4f %% of reading)",
               n_checks, worst_err, worst_rel);
    else
      $display("RESULT: %0d FAILURE(S) in %0d checks", n_fail, n_checks);

    $fclose(fd);
    $finish;
  end

endmodule
