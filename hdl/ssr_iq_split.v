// ssr_iq_split.v
// One 256-bit complex SSR beat -> two 256-bit C2R beats (Q padded to 0).
// DAC_A (s20 / vout20) gets I + j0.  DAC_B (s00 / vout00) gets Q + j0.
// At NCO 0, C2R analog is I on DAC_A and Q on DAC_B.

`timescale 1ns / 1ps

module ssr_iq_split #(
    parameter integer G_SSR = 8
) (
    input  wire                    aclk,
    input  wire                    aresetn,
    input  wire [G_SSR*32-1:0]     s_axis_tdata,
    input  wire                    s_axis_tvalid,
    output wire                    s_axis_tready,
    output wire [G_SSR*32-1:0]     m_i_axis_tdata,
    output wire                    m_i_axis_tvalid,
    input  wire                    m_i_axis_tready,
    output wire [G_SSR*32-1:0]     m_q_axis_tdata,
    output wire                    m_q_axis_tvalid,
    input  wire                    m_q_axis_tready
);

    wire both_ready = m_i_axis_tready & m_q_axis_tready;
    assign s_axis_tready   = both_ready;
    assign m_i_axis_tvalid = s_axis_tvalid & both_ready;
    assign m_q_axis_tvalid = s_axis_tvalid & both_ready;

    genvar k;
    generate
        for (k = 0; k < G_SSR; k = k + 1) begin : g_lane
            wire [15:0] i_s = s_axis_tdata[32*k+15:32*k];
            wire [15:0] q_s = s_axis_tdata[32*k+31:32*k+16];
            assign m_i_axis_tdata[32*k+15:32*k]    = i_s;
            assign m_i_axis_tdata[32*k+31:32*k+16] = 16'sd0;
            assign m_q_axis_tdata[32*k+15:32*k]    = q_s;
            assign m_q_axis_tdata[32*k+31:32*k+16] = 16'sd0;
        end
    endgenerate

endmodule
