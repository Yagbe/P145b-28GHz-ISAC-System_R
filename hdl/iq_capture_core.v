// Paired I/Q capture into dual-clock block RAM.
//
// I and Q come from two RFDC ADC slices on the same tile clock. A beat is
// stored only on a clock where both tvalid pins are high, and both halves
// go to the same address, so stored beat k of I and stored beat k of Q
// were presented on the same ADC clock. A clock where only one side is
// valid is an I/Q fault. A clock where neither side is valid is a gap:
// nothing was presented, so nothing is lost, but the stored beats are no
// longer evenly spaced in time. Gaps are counted and the index of the
// first one is kept. In strict mode a gap makes the capture invalid.
//
// tvalid only says a beat was presented. It does not prove the two ADC
// slices sampled the same instant; that needs a known-signal test.
//
// The RFDC has no tready, so tready is tied high. Nothing is ever
// written that was not received.
//
// Status flags (pl_clk domain, updated together when done_stb pulses):
//   complete       all BEATS pairs stored
//   valid          complete, no fault, no timeout, and no gap in strict mode
//   iq_mismatch    one side valid without the other after the first pair
//   start_mismatch one side valid without the other before the first pair
//   gap            at least one clock with neither side valid after the first pair
//   timeout        no first pair within START_TIMEOUT, RUN_SLACK clocks
//                  without a pair, or the pl_clk watchdog expired
//   overflow       start arrived while busy or while lock was high (ignored)

`timescale 1ns / 1ps

module iq_capture_core #(
    parameter integer DATA_BITS     = 128,
    parameter integer AW            = 13,
    parameter integer START_TIMEOUT = 65535,
    parameter integer RUN_SLACK     = 1024,
    parameter integer PL_WATCHDOG   = 4000000
) (
    input  wire                 adc_clk,
    input  wire                 adc_resetn,
    input  wire [DATA_BITS-1:0] i_tdata,
    input  wire                 i_tvalid,
    output wire                 i_tready,
    input  wire [DATA_BITS-1:0] q_tdata,
    input  wire                 q_tvalid,
    output wire                 q_tready,

    input  wire                 pl_clk,
    input  wire                 pl_resetn,
    input  wire                 start,
    input  wire                 lock,
    input  wire                 strict,
    input  wire [AW-1:0]        rd_addr,
    output reg  [DATA_BITS-1:0] rd_i,
    output reg  [DATA_BITS-1:0] rd_q,

    output reg                  busy,
    output reg                  done_stb,
    output reg                  complete,
    output reg                  valid,
    output reg                  iq_mismatch,
    output reg                  start_mismatch,
    output reg                  gap,
    output reg                  timeout,
    output reg                  overflow,
    output reg  [15:0]          beats_stored,
    output reg  [15:0]          mismatch_count,
    output reg  [15:0]          gap_count,
    output reg  [15:0]          first_gap_idx,
    output reg  [15:0]          first_mismatch_idx,
    output reg  [15:0]          start_wait
);
    localparam integer BEATS = 1 << AW;

    assign i_tready = 1'b1;
    assign q_tready = 1'b1;

    (* ram_style = "block" *) reg [DATA_BITS-1:0] i_mem [0:BEATS-1];
    (* ram_style = "block" *) reg [DATA_BITS-1:0] q_mem [0:BEATS-1];

    reg                 we;
    reg [AW-1:0]        waddr;
    reg [DATA_BITS-1:0] wi, wq;

    always @(posedge adc_clk)
        if (we) begin
            i_mem[waddr] <= wi;
            q_mem[waddr] <= wq;
        end

    always @(posedge pl_clk) begin
        rd_i <= i_mem[rd_addr];
        rd_q <= q_mem[rd_addr];
    end

    function [15:0] inc_sat;
        input [15:0] x;
        inc_sat = (x == 16'hffff) ? x : x + 16'd1;
    endfunction

    // ---------------- ADC clock ----------------
    localparam [1:0] A_IDLE = 2'd0, A_WAIT = 2'd1, A_RUN = 2'd2;

    reg                 req_tog_pl;
    (* ASYNC_REG = "TRUE" *) reg [2:0] req_sync;
    reg                 req_seen;
    reg                 done_tog_adc;
    reg [1:0]           ast;
    reg [AW-1:0]        n;
    reg [16:0]          wait_cnt;
    reg [15:0]          slack_cnt;

    // Held stable from the done toggle until the next request.
    reg        a_complete, a_timeout, a_mm, a_smm, a_gap;
    reg [15:0] a_stored, a_mmc, a_gapc, a_fgap, a_fmm, a_swait;

    wire pair_v = i_tvalid & q_tvalid;
    wire one_v  = i_tvalid ^ q_tvalid;

    always @(posedge adc_clk) begin
        if (!adc_resetn) begin
            req_sync     <= 3'b000;
            req_seen     <= 1'b0;
            done_tog_adc <= 1'b0;
            ast          <= A_IDLE;
            we           <= 1'b0;
            n            <= {AW{1'b0}};
            wait_cnt     <= 17'd0;
            slack_cnt    <= 16'd0;
            a_complete   <= 1'b0;
            a_timeout    <= 1'b0;
            a_mm         <= 1'b0;
            a_smm        <= 1'b0;
            a_gap        <= 1'b0;
            a_stored     <= 16'd0;
            a_mmc        <= 16'd0;
            a_gapc       <= 16'd0;
            a_fgap       <= 16'd0;
            a_fmm        <= 16'd0;
            a_swait      <= 16'd0;
        end else begin
            req_sync <= {req_sync[1:0], req_tog_pl};
            we <= 1'b0;
            case (ast)
                A_IDLE: begin
                    if (req_sync[2] != req_seen) begin
                        req_seen   <= req_sync[2];
                        n          <= {AW{1'b0}};
                        wait_cnt   <= 17'd0;
                        slack_cnt  <= 16'd0;
                        a_complete <= 1'b0;
                        a_timeout  <= 1'b0;
                        a_mm       <= 1'b0;
                        a_smm      <= 1'b0;
                        a_gap      <= 1'b0;
                        a_stored   <= 16'd0;
                        a_mmc      <= 16'd0;
                        a_gapc     <= 16'd0;
                        a_fgap     <= 16'd0;
                        a_fmm      <= 16'd0;
                        a_swait    <= 16'd0;
                        ast        <= A_WAIT;
                    end
                end
                A_WAIT: begin
                    if (pair_v) begin
                        we       <= 1'b1;
                        waddr    <= {AW{1'b0}};
                        wi       <= i_tdata;
                        wq       <= q_tdata;
                        a_stored <= 16'd1;
                        a_swait  <= (wait_cnt > 17'd65535) ? 16'hffff : wait_cnt[15:0];
                        n        <= {{(AW-1){1'b0}}, 1'b1};
                        ast      <= A_RUN;
                    end else begin
                        if (one_v) begin
                            a_smm <= 1'b1;
                            a_mmc <= inc_sat(a_mmc);
                        end
                        if (wait_cnt >= START_TIMEOUT) begin
                            a_timeout    <= 1'b1;
                            a_swait      <= 16'hffff;
                            done_tog_adc <= ~done_tog_adc;
                            ast          <= A_IDLE;
                        end else
                            wait_cnt <= wait_cnt + 17'd1;
                    end
                end
                A_RUN: begin
                    if (pair_v) begin
                        we        <= 1'b1;
                        waddr     <= n;
                        wi        <= i_tdata;
                        wq        <= q_tdata;
                        a_stored  <= a_stored + 16'd1;
                        slack_cnt <= 16'd0;
                        if (n == BEATS - 1) begin
                            a_complete   <= 1'b1;
                            done_tog_adc <= ~done_tog_adc;
                            ast          <= A_IDLE;
                        end else
                            n <= n + 1'b1;
                    end else begin
                        if (one_v) begin
                            if (!a_mm)
                                a_fmm <= n;
                            a_mm  <= 1'b1;
                            a_mmc <= inc_sat(a_mmc);
                        end else begin
                            if (!a_gap)
                                a_fgap <= n;
                            a_gap  <= 1'b1;
                            a_gapc <= inc_sat(a_gapc);
                        end
                        if (slack_cnt >= RUN_SLACK) begin
                            a_timeout    <= 1'b1;
                            done_tog_adc <= ~done_tog_adc;
                            ast          <= A_IDLE;
                        end else
                            slack_cnt <= slack_cnt + 16'd1;
                    end
                end
                default: ast <= A_IDLE;
            endcase
        end
    end

    // ---------------- PL clock ----------------
    // The a_* registers are stable for the whole time the done toggle
    // takes to cross three flops, so sampling them on the event is safe.
    (* ASYNC_REG = "TRUE" *) reg [2:0] done_sync;
    reg        done_seen;
    reg [31:0] wd;

    always @(posedge pl_clk) begin
        if (!pl_resetn) begin
            req_tog_pl         <= 1'b0;
            done_sync          <= 3'b000;
            done_seen          <= 1'b0;
            wd                 <= 32'd0;
            busy               <= 1'b0;
            done_stb           <= 1'b0;
            complete           <= 1'b0;
            valid              <= 1'b0;
            iq_mismatch        <= 1'b0;
            start_mismatch     <= 1'b0;
            gap                <= 1'b0;
            timeout            <= 1'b0;
            overflow           <= 1'b0;
            beats_stored       <= 16'd0;
            mismatch_count     <= 16'd0;
            gap_count          <= 16'd0;
            first_gap_idx      <= 16'd0;
            first_mismatch_idx <= 16'd0;
            start_wait         <= 16'd0;
        end else begin
            done_sync <= {done_sync[1:0], done_tog_adc};
            done_stb  <= 1'b0;

            if (start) begin
                if (busy || lock)
                    overflow <= 1'b1;
                else begin
                    req_tog_pl         <= ~req_tog_pl;
                    busy               <= 1'b1;
                    wd                 <= 32'd0;
                    complete           <= 1'b0;
                    valid              <= 1'b0;
                    iq_mismatch        <= 1'b0;
                    start_mismatch     <= 1'b0;
                    gap                <= 1'b0;
                    timeout            <= 1'b0;
                    overflow           <= 1'b0;
                    beats_stored       <= 16'd0;
                    mismatch_count     <= 16'd0;
                    gap_count          <= 16'd0;
                    first_gap_idx      <= 16'd0;
                    first_mismatch_idx <= 16'd0;
                    start_wait         <= 16'd0;
                end
            end

            if (done_sync[2] != done_seen) begin
                done_seen <= done_sync[2];
                if (busy) begin
                    busy               <= 1'b0;
                    done_stb           <= 1'b1;
                    complete           <= a_complete;
                    timeout            <= a_timeout;
                    iq_mismatch        <= a_mm;
                    start_mismatch     <= a_smm;
                    gap                <= a_gap;
                    valid              <= a_complete & ~a_timeout & ~a_mm & ~a_smm
                                          & ~(strict & a_gap);
                    beats_stored       <= a_stored;
                    mismatch_count     <= a_mmc;
                    gap_count          <= a_gapc;
                    first_gap_idx      <= a_fgap;
                    first_mismatch_idx <= a_fmm;
                    start_wait         <= a_swait;
                end
            end else if (busy && !start) begin
                if (wd >= PL_WATCHDOG) begin
                    busy     <= 1'b0;
                    done_stb <= 1'b1;
                    timeout  <= 1'b1;
                    complete <= 1'b0;
                    valid    <= 1'b0;
                end else
                    wd <= wd + 32'd1;
            end
        end
    end
endmodule
