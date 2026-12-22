// =============================================================================
// rtf_freq_meter.v
// Digital back-end for a resistance-to-frequency (RTF) sensor readout.
//
// The analog RTF front end outputs a square wave whose period scales with the
// sensor resistance (66.4 kHz at 1 MOhm ... 1.389 MHz at 40 kOhm). This block
// measures that period in system-clock cycles using reciprocal counting:
//
//   period_sum = number of clk cycles spanned by N_AVG = 2^N_AVG_LOG2
//                consecutive oscillator periods  (+/- 1 cycle)
//
// Because the window opens and closes on oscillator edges (not on a fixed
// time gate), the only error is +/-1 clk cycle over the whole window, so the
// relative resolution improves as N_AVG grows. Measuring period instead of
// frequency also gives a code that rises with sensor resistance, with no
// hardware divider.
//
//   osc_in --> [2-FF synchronizer] --> [edge detect] --> rise
//                                                         |
//   start  -------------------------------------------> [FSM] --> period_sum
//                                       IDLE -> ARM -> MEAS        done, busy
//                                                                  timeout
//
// osc_in is asynchronous to clk, so it passes through a 2-flop synchronizer
// before any logic uses it. Its high and low times must each be at least
// 2 clk cycles (1.389 MHz has 18 cycles per half period at 50 MHz).
//
// If no rising edge arrives for TIMEOUT_CYC cycles (oscillator stopped, e.g.
// open sensor), the measurement aborts with timeout = 1 and period_sum = 0.
// =============================================================================
`timescale 1ns/1ps

module rtf_freq_meter #(
    parameter N_AVG_LOG2  = 6,     // average over 2^6 = 64 oscillator periods (>= 1)
    parameter CNT_W       = 24,    // width of the cycle counter and result
    parameter TIMEOUT_CYC = 4096   // max clk cycles allowed between two rising edges
) (
    input  wire             clk,
    input  wire             rst_n,      // asynchronous, active-low reset
    input  wire             start,      // 1-cycle pulse, synchronous to clk
    input  wire             osc_in,     // asynchronous oscillator output (analog front end)
    output reg  [CNT_W-1:0] period_sum, // clk cycles across N_AVG oscillator periods
    output reg              done,       // 1-cycle pulse when a measurement ends
    output reg              busy,       // high from start until done
    output reg              timeout     // set when the oscillator stops; cleared by start
);

    localparam integer N_AVG = 1 << N_AVG_LOG2;
    localparam integer TO_W  = $clog2(TIMEOUT_CYC + 1);

    // -------------------------------------------------------------------------
    // Clock-domain crossing: 2-flop synchronizer, then a third flop for edges
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg sync1, sync2;
    reg sync3;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sync1 <= 1'b0;
            sync2 <= 1'b0;
            sync3 <= 1'b0;
        end else begin
            sync1 <= osc_in;   // may go metastable; never used directly
            sync2 <= sync1;    // settled copy of osc_in
            sync3 <= sync2;    // previous value, for edge detection
        end
    end

    wire rise = sync2 & ~sync3;   // 1-cycle pulse on each rising edge of osc_in

    // -------------------------------------------------------------------------
    // Control FSM and counters
    // -------------------------------------------------------------------------
    localparam [1:0] S_IDLE = 2'd0,   // wait for start
                     S_ARM  = 2'd1,   // wait for the first rising edge
                     S_MEAS = 2'd2;   // count clk cycles over N_AVG periods

    reg [1:0]            state;
    reg [CNT_W-1:0]      clk_cnt;   // clk cycles since the window opened
    reg [N_AVG_LOG2-1:0] edge_cnt;  // rising edges seen inside the window
    reg [TO_W-1:0]       idle_cnt;  // clk cycles since the last rising edge

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            clk_cnt    <= {CNT_W{1'b0}};
            edge_cnt   <= {N_AVG_LOG2{1'b0}};
            idle_cnt   <= {TO_W{1'b0}};
            period_sum <= {CNT_W{1'b0}};
            done       <= 1'b0;
            busy       <= 1'b0;
            timeout    <= 1'b0;
        end else begin
            done <= 1'b0;                          // done is a single-cycle pulse

            case (state)
                S_IDLE: begin
                    if (start) begin
                        state    <= S_ARM;
                        busy     <= 1'b1;
                        timeout  <= 1'b0;
                        idle_cnt <= {TO_W{1'b0}};
                    end
                end

                S_ARM: begin
                    if (rise) begin                // first edge opens the window
                        state    <= S_MEAS;
                        clk_cnt  <= {{(CNT_W-1){1'b0}}, 1'b1};
                        edge_cnt <= {N_AVG_LOG2{1'b0}};
                        idle_cnt <= {TO_W{1'b0}};
                    end else if (idle_cnt == TIMEOUT_CYC - 1) begin
                        state      <= S_IDLE;      // no oscillation: abort
                        busy       <= 1'b0;
                        timeout    <= 1'b1;
                        done       <= 1'b1;
                        period_sum <= {CNT_W{1'b0}};
                    end else begin
                        idle_cnt <= idle_cnt + 1'b1;
                    end
                end

                S_MEAS: begin
                    if (rise) begin
                        idle_cnt <= {TO_W{1'b0}};
                        if (edge_cnt == N_AVG - 1) begin   // N_AVG-th edge closes it
                            period_sum <= clk_cnt;
                            state      <= S_IDLE;
                            busy       <= 1'b0;
                            done       <= 1'b1;
                        end else begin
                            edge_cnt <= edge_cnt + 1'b1;
                            clk_cnt  <= clk_cnt + 1'b1;
                        end
                    end else if (idle_cnt == TIMEOUT_CYC - 1) begin
                        state      <= S_IDLE;      // oscillator stopped mid-window
                        busy       <= 1'b0;
                        timeout    <= 1'b1;
                        done       <= 1'b1;
                        period_sum <= {CNT_W{1'b0}};
                    end else begin
                        idle_cnt <= idle_cnt + 1'b1;
                        clk_cnt  <= clk_cnt + 1'b1;
                    end
                end

                default: begin
                    state <= S_IDLE;
                    busy  <= 1'b0;
                end
            endcase
        end
    end

endmodule
