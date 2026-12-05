// PL receiver for one OFDM waveform that carries QPSK video and is used for
// stationary sensing at the same time. Besides the video and the 1D delay
// profile, it builds an 8x2048 range-Doppler map from the pilots at full delay
// resolution. The video is equalized with a channel estimate averaged over 16
// subcarriers. All signal processing is here; the ARM only writes control
// registers and reads results. The AXI address is 17 bits wide.
//
// One acquisition, in order:
//   capture   iq_capture_core: paired I/Q beats with fault/gap/timeout status
//   front     NCO mix (one step per ADC sample), linear stretch onto the
//             transmitter grid, coarse (step 2) / fine (step 1, +-40) search
//             for the training body
//   symbol 0  FFT. H = Y * conj(X_train) * sqrt(2); X_train is QPSK, so this
//             is sign flips only and never divides.
//   sensing   |IFFT(H)|^2 over delays -256..255 (bin 256 = FFT window start),
//             peak, and the difference from a stored baseline profile
//   RD map    training H on symbol 0; pilot Y on symbols 1..7 (pilots=1+0j);
//             nearest-pilot fill; 8-pt Doppler; IFFT -> 8x2048 map @ 0x8000.
//             Every delay sample is kept, about 17 cm per column.
//   smooth    Havg = mean of the training H over used bins ui-8..ui+7
//             (sum >> 4); the 8 edge bins at each end keep the raw H. The
//             raw H is used for the delay profile and the RD map.
//   data      symbols 1..7: FFT, z = Y * conj(Havg) (= Y/H scaled by |H|^2,
//             so weak bins cannot blow up), pilot sum ref, z * conj(ref) for
//             the common phase, QPSK bits = (Re < 0, Im < 0) on the inner bins
//   payload   magic, frame index, frame count, XOR-16 checksum, NPIXELS
//             pixels, same layout as notebooks/video_link.py pack_payload
// Common phase (including residual CFO) is removed per symbol from the
// pilots. Coarse frequency is MIX_INC, written by the ARM.
//
// Two image buffers (same dual-bank BRAMs, separate shown pointers):
//   VALID  changes only when MAGIC and checksum pass (image_valid sticky)
//   SOFT   published after every completed QPSK payload decode (fixed
//          video_link layout; MAGIC/checksum not required), so it is
//          unverified demapper output.
// The delay profile buffer changes after every acquisition whose capture
// was valid and whose frame fits in the capture.
//
// Registers (byte address = word * 4)
//   0  CTRL        bit0 run (repeat), bit1 strict gaps (reset 1), bit2 arm,
//                  bit3 next profile becomes the baseline, bit4 clear baseline
//   1  STATUS      see below
//   2  LAG         training body lag on the stretched grid
//   3  RATE_STEP   receiver/transmitter sample-rate ratio, Q32
//   4  MIX_INC     NCO step per receiver sample
//   5  FRAME_ID    {8'd0, index of shown image, 8'd0, index in this frame}
//   6  CPE_SHIFT   {16'd0, largest pilot normalising shift, smallest}
//   7  PEAK_DELAY  delay bin of the profile maximum (256 = window start)
//   8  PEAK_PWR    profile maximum
//   9  CHECKSUM    {received, computed}
//   10 LAG_LO      coarse search start (reset 0)
//   11 LAG_HI      coarse search end (reset 20480, clamped to N_CAP-2089)
//   12 MAG_HI      13 MAG_LO  correlation power at LAG
//   14 COARSE      coarse-pass winner
//   15 CAP_CNT     {I/Q mismatch count, gap count}
//   16 CAP_IDX     {first mismatch beat, first gap beat}
//   17 CAP_BEATS   {start wait clocks, beats stored}
//   18 COUNTS      {capture attempts, frames processed}
//   19 MAGIC       {8'd0, frame count field, magic field}
//   20 S1_HI 21 S1_LO 22 S2_HI 23 S2_LO  decision quality sums over the inner
//                  bins: S1 = sum(|Re|+|Im|), S2 = sum(||Re|-|Im||), each term
//                  >> 16. S2/S1 is 0 for a perfect QPSK cloud.
//   24 DEC_COUNTS  {checksum-valid frames, magic-valid frames}
//   25 DIFF_MAX_BIN 26 DIFF_MAX  27 DIFF_MIN_BIN 28 DIFF_MIN  (signed)
//   29 VERSION
//   30 DIFF_GUARD  bins 256-G..256+G are left out of the DIFF_MAX/MIN search
//                  (reset 6), since sub-sample timing changes the shape of the
//                  direct-path peak between captures. The difference profile
//                  itself covers every bin.
//   31 SOFT_INFO   {soft_image_counter[15:0], soft_pix_count[14:0],
//                  soft_image_valid}
//   0x2000 + 4*w   VALID shown image, pixels 4w..4w+3 in bytes 0..3 (576 words)
//   0x3000 + 4*w   SOFT shown image (same packing; unverified demapper output)
//   0x4000 + 4*d   delay profile, d = 0..511
//   0x5000 + 4*d   profile minus baseline (signed, saturated)
//   0x6000 + 4*d   baseline profile
//   0x8000 + 4*(row*2048+bin) RD power, bin 0..2047, bin 1024 = 0 delay.
//                             Doppler row 4 = 0 Hz. Map ends at 0x17FFF.
//   word 32 PEAK_DOPP   Doppler row of RD peak
//   word 33 RD_INFO     {rd_frame_count[15:0], peak_dopp[7:0], rd_valid}
// STATUS
//   0 busy  1 front_valid  2 cap_complete  3 cap_valid  4 iq_mismatch
//   5 start_mismatch  6 gap  7 timeout  8 overflow  9 map_valid
//   10 magic_ok  11 checksum_ok  12 image_valid (shown image passed checksum)
//   13 baseline_valid  14 fit_err (frame does not fit after LAG)
//   15 cpe_zero (pilot sum was zero)  23:16 state  31:24 frames processed
// Flags 1, 9, 10, 11, 14, 15 describe the latest acquisition and are cleared
// when it starts. soft_image_valid / image_valid are sticky until reset.

`timescale 1ns / 1ps

module pl_ofdm_isac_rd_fine #(
    parameter integer AW            = 13,
    parameter integer START_TIMEOUT = 65535,
    parameter integer RUN_SLACK     = 1024,
    parameter integer PL_WATCHDOG   = 4000000,
    parameter integer GAP_CYCLES    = 20000,
    // Data is decoded on used bins INNER_LO..INNER_HI-1. The defaults carry
    // 2304 pixels; a narrower band such as 124..379 (~463-678 MHz) fits 1536.
    parameter integer INNER_LO     = 96,
    parameter integer INNER_HI     = 544,
    parameter integer NPIXELS      = 2304,
    // 0x15AE0009, read back at VERSION (word 29)
    parameter integer VERSION_ID   = 363724809
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 pl_clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET pl_resetn" *)
    input  wire         pl_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 pl_resetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire         pl_resetn,
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 adc_clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF I_AXIS:Q_AXIS, ASSOCIATED_RESET adc_resetn, FREQ_HZ 240000000" *)
    input  wire         adc_clk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 adc_resetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire         adc_resetn,
    input  wire         arm,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 I_AXIS TDATA" *)
    input  wire [127:0] i_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 I_AXIS TVALID" *)
    input  wire         i_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 I_AXIS TREADY" *)
    output wire         i_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 Q_AXIS TDATA" *)
    input  wire [127:0] q_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 Q_AXIS TVALID" *)
    input  wire         q_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 Q_AXIS TREADY" *)
    output wire         q_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME S_AXI, DATA_WIDTH 32, PROTOCOL AXI4LITE, ADDR_WIDTH 17, HAS_BURST 0, HAS_LOCK 0, HAS_PROT 0, HAS_CACHE 0, HAS_QOS 0, HAS_REGION 0" *)
    input  wire [16:0]  s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *)
    input  wire         s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *)
    output reg          s_axi_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)
    input  wire [31:0]  s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)
    input  wire [3:0]   s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)
    input  wire         s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)
    output reg          s_axi_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)
    output wire [1:0]   s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)
    output reg          s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)
    input  wire         s_axi_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)
    input  wire [16:0]  s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *)
    input  wire         s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *)
    output reg          s_axi_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)
    output reg  [31:0]  s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)
    output wire [1:0]   s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)
    output reg          s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)
    input  wire         s_axi_rready
);
    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;

    localparam integer N_BEAT   = 1 << AW;
    localparam integer N_CAP    = N_BEAT * 8;
    localparam integer MAX_LAG  = N_CAP - 2048 - 41;
    localparam integer FINE_MAX = N_CAP - 2048;
    localparam integer FIT_MAX  = N_CAP - 7 * 2560 - 2048;
    localparam [16:0] MAX_LAG17  = MAX_LAG;
    localparam [16:0] FINE_MAX17 = FINE_MAX;
    localparam [16:0] FIT_MAX17  = FIT_MAX;
    // Reset values of RATE_STEP and MIX_INC. RATE_DEFAULT is 13785/20480 in
    // Q32 (receiver samples per transmitted frame, measured over the air).
    // The ARM normally writes both registers.
    localparam [31:0] RATE_DEFAULT = 32'd2890924032;
    localparam [31:0] MIX_DEFAULT  = 32'd2326479564;
    localparam [31:0] VERSION      = VERSION_ID;
    localparam integer PAY_END     = 48 + (NPIXELS * 2);
    localparam [15:0] MAGIC_WORD   = 16'hA55A;
    localparam integer H_GAIN      = 4;

    reg signed [15:0] lut [0:1023];
    reg signed [15:0] train_re [0:2047];
    reg signed [15:0] train_im [0:2047];
    reg        [1:0]  trbits [0:639];
    initial begin
        `include "cos_q15_1024.vh"
        `include "isac_train.vh"
        `include "isac_tables.vh"
    end

    (* ram_style = "block" *) reg signed [15:0] bb_re [0:N_CAP-1];
    (* ram_style = "block" *) reg signed [15:0] bb_im [0:N_CAP-1];
    (* ram_style = "block" *) reg signed [17:0] h_re [0:639];
    (* ram_style = "block" *) reg signed [17:0] h_im [0:639];
    // Smoothed copy used only by the QPSK equalizer. Sensing reads h_*.
    (* ram_style = "block" *) reg signed [17:0] hs_re [0:639];
    (* ram_style = "block" *) reg signed [17:0] hs_im [0:639];
    (* ram_style = "block" *) reg signed [35:0] z_re [0:639];
    (* ram_style = "block" *) reg signed [35:0] z_im [0:639];
    (* ram_style = "block" *) reg        [31:0] dly_mem [0:1023];
    (* ram_style = "block" *) reg signed [31:0] diff_mem [0:1023];
    (* ram_style = "block" *) reg signed [15:0] g_re [0:5119];
    (* ram_style = "block" *) reg signed [15:0] g_im [0:5119];
    (* ram_style = "block" *) reg [15:0] rd_mem [0:32767];
    (* ram_style = "block" *) reg signed [15:0] row_re [0:2047];
    (* ram_style = "block" *) reg signed [15:0] row_im [0:2047];
    (* ram_style = "block" *) reg        [31:0] base_mem [0:511];
    (* ram_style = "block" *) reg        [31:0] base_ax [0:511];
    // {buffer, word}: two banks of 576 words, four 2-bit pixels per word.
    // Valid (img*) and soft (soft*) each have their own double buffer, so a
    // soft publish after a failed checksum leaves the last valid image alone.
    reg [1:0] img0 [0:2047];
    reg [1:0] img1 [0:2047];
    reg [1:0] img2 [0:2047];
    reg [1:0] img3 [0:2047];
    reg [1:0] soft0 [0:2047];
    reg [1:0] soft1 [0:2047];
    reg [1:0] soft2 [0:2047];
    reg [1:0] soft3 [0:2047];

    // ---------------- capture ----------------
    reg           cap_start;
    reg           strict;
    reg  [AW-1:0] beat_raddr;
    wire [127:0]  beat_i, beat_q;
    wire cap_busy, cap_done, cap_complete, cap_valid, cap_iq_mm, cap_start_mm;
    wire cap_gap, cap_timeout, cap_overflow;
    wire [15:0] cap_beats, cap_mm_cnt, cap_gap_cnt, cap_first_gap, cap_first_mm, cap_start_wait;

    iq_capture_core #(
        .DATA_BITS(128), .AW(AW), .START_TIMEOUT(START_TIMEOUT),
        .RUN_SLACK(RUN_SLACK), .PL_WATCHDOG(PL_WATCHDOG)
    ) u_cap (
        .adc_clk(adc_clk), .adc_resetn(adc_resetn),
        .i_tdata(i_axis_tdata), .i_tvalid(i_axis_tvalid), .i_tready(i_axis_tready),
        .q_tdata(q_axis_tdata), .q_tvalid(q_axis_tvalid), .q_tready(q_axis_tready),
        .pl_clk(pl_clk), .pl_resetn(pl_resetn),
        .start(cap_start), .lock(1'b0), .strict(strict),
        .rd_addr(beat_raddr), .rd_i(beat_i), .rd_q(beat_q),
        .busy(cap_busy), .done_stb(cap_done), .complete(cap_complete), .valid(cap_valid),
        .iq_mismatch(cap_iq_mm), .start_mismatch(cap_start_mm), .gap(cap_gap),
        .timeout(cap_timeout), .overflow(cap_overflow), .beats_stored(cap_beats),
        .mismatch_count(cap_mm_cnt), .gap_count(cap_gap_cnt),
        .first_gap_idx(cap_first_gap), .first_mismatch_idx(cap_first_mm),
        .start_wait(cap_start_wait)
    );

    // ---------------- FFT ----------------
    reg        fft_start, fft_inverse, fft_load_we, fft_wait;
    reg [10:0] fft_load_addr, fft_rd_addr;
    reg signed [15:0] fft_load_re, fft_load_im;
    wire       fft_busy, fft_done;
    wire signed [15:0] fft_rd_re, fft_rd_im;

    fft2048 u_fft (
        .clk(pl_clk), .aresetn(pl_resetn),
        .start(fft_start), .inverse(fft_inverse),
        .load_we(fft_load_we), .load_addr(fft_load_addr),
        .load_re(fft_load_re), .load_im(fft_load_im),
        .busy(fft_busy), .done(fft_done),
        .rd_addr(fft_rd_addr), .rd_re(fft_rd_re), .rd_im(fft_rd_im)
    );

    // ---------------- helpers ----------------
    function signed [15:0] sat33;
        input signed [32:0] v;
        begin
            if (v > 33'sd32767)
                sat33 = 16'sd32767;
            else if (v < -33'sd32768)
                sat33 = -16'sd32768;
            else
                sat33 = v[15:0];
        end
    endfunction

    function signed [15:0] sat22;
        input signed [21:0] v;
        begin
            if (v > 22'sd32767)
                sat22 = 16'sd32767;
            else if (v < -22'sd32768)
                sat22 = -16'sd32768;
            else
                sat22 = v[15:0];
        end
    endfunction

    function signed [31:0] sat_diff;
        input signed [32:0] v;
        begin
            if (v > 33'sd2147483647)
                sat_diff = 32'sh7fffffff;
            else if (v < -33'sd2147483648)
                sat_diff = 32'sh80000000;
            else
                sat_diff = v[31:0];
        end
    endfunction

    function signed [15:0] lut_cos;
        input [31:0] ph;
        reg [1:0] q;
        reg [9:0] idx, inv;
        begin
            q = ph[31:30];
            idx = ph[29:20];
            inv = 10'd1023 - idx;
            case (q)
                2'd0: lut_cos = lut[idx];
                2'd1: lut_cos = -lut[inv];
                2'd2: lut_cos = -lut[idx];
                default: lut_cos = lut[inv];
            endcase
        end
    endfunction

    function signed [15:0] lut_sin;
        input [31:0] ph;
        reg [1:0] q;
        reg [9:0] idx, inv;
        begin
            q = ph[31:30];
            idx = ph[29:20];
            inv = 10'd1023 - idx;
            case (q)
                2'd0: lut_sin = lut[inv];
                2'd1: lut_sin = lut[idx];
                2'd2: lut_sin = -lut[inv];
                default: lut_sin = -lut[idx];
            endcase
        end
    endfunction

    function signed [15:0] pick_lane;
        input [127:0] word;
        input [2:0] lane;
        pick_lane = word[lane * 16 +: 16];
    endfunction

    // Used-bin index i (0..639) to FFT bin, video_link.used_bins order.
    function [10:0] bin_of;
        input [9:0] i;
        bin_of = (i < 10'd320) ? (11'd1728 + {1'b0, i}) : ({1'b0, i} - 11'd319);
    endfunction

    function is_inner;
        input [9:0] i;
        is_inner = (i[2:0] != 3'd0) && (i >= INNER_LO) && (i < INNER_HI);
    endfunction

    function fits18;
        input signed [47:0] v;
        fits18 = (v >= -48'sd131072) && (v <= 48'sd131071);
    endfunction

    // ---------------- control registers ----------------
    reg        run;
    reg [31:0] rate_step, mix_inc;
    reg [16:0] lag_lo, lag_hi;
    reg [7:0]  guard;
    reg        busy, arm_overrun, arm_reg, arm_d;
    reg        base_req, base_clr;
    reg        front_valid, map_valid, magic_ok, checksum_ok, image_valid;
    reg        soft_image_valid;
    reg        baseline_valid, fit_err, cpe_zero;
    reg [23:0] frame_count;
    reg [15:0] attempt_count, magic_count, check_count, soft_count;
    reg [14:0] soft_pix_count;
    reg [16:0] lag_q, coarse_q;
    reg [63:0] mag_q;
    reg [7:0]  index_q, shown_index, count_q;
    reg [15:0] magic_q, check_rx_q, check_calc_q;
    reg [9:0]  peak_delay_q;
    reg [31:0] peak_pwr_q;
    reg [9:0]  dmax_bin_q, dmin_bin_q;
    reg signed [31:0] dmax_q, dmin_q;
    reg [63:0] s1_q, s2_q;
    reg [7:0]  sh_min_q, sh_max_q;
    reg        shown_img, shown_soft, wimg, wsoft, shown_map, wmap;
    reg        shown_rd, w_rd, rd_valid;
    reg [7:0]  peak_dopp_q;
    reg [15:0] rd_frame_count;
    reg [15:0] rd_best_pwr;
    reg [10:0] rd_best_di;
    reg [2:0]  rd_best_row;

    wire arm_any  = arm | arm_reg;
    wire arm_rise = arm_any & ~arm_d;

    // ---------------- block RAM ports ----------------
    reg               bb_we;
    reg [15:0]        bb_waddr, bb_raddr;
    reg signed [15:0] bb_wre, bb_wim, bb_s_re, bb_s_im;
    reg [10:0]        tr_raddr;
    reg signed [15:0] tr_s_re, tr_s_im;
    reg               h_we;
    reg [9:0]         h_waddr, h_raddr;
    reg signed [17:0] h_wre, h_wim, h_s_re, h_s_im;
    reg               hs_we;
    reg [9:0]         hs_waddr, hs_raddr;
    reg signed [17:0] hs_wre, hs_wim, hs_s_re, hs_s_im;
    reg signed [21:0] hs_acc_re, hs_acc_im;
    reg [4:0]         hs_k;
    reg               z_we;
    reg               g_we;
    reg [12:0]        g_waddr, g_raddr;
    reg signed [15:0] g_wre, g_wim, g_s_re, g_s_im;
    reg               rd_we;
    reg [14:0]        rd_waddr;
    reg [15:0]        rd_wdata, rd_rdata;
    reg               row_we;
    reg [10:0]        row_waddr, row_raddr;
    reg signed [15:0] row_wre, row_wim, row_s_re, row_s_im;
    reg [9:0]         z_waddr, z_raddr;
    reg signed [35:0] z_wre, z_wim, z_s_re, z_s_im;
    reg               dly_we;
    reg [9:0]         dly_waddr;
    reg [31:0]        dly_wdata;
    reg signed [31:0] diff_wdata;
    reg               base_we;
    reg [8:0]         base_waddr, base_raddr;
    reg [31:0]        base_wdata, base_s;
    reg               img_we;
    reg [1:0]         img_lane;
    reg [10:0]        img_waddr, soft_waddr;
    reg [1:0]         img_wdata;

    reg [16:0]  ar_hold, aw_hold;
    reg [31:0]  w_hold;
    reg         aw_pending, w_pending, rd_wait;
    reg [31:0]  dly_r, base_r;
    reg signed [31:0] diff_r;
    reg [1:0]   img_r0, img_r1, img_r2, img_r3;
    reg [1:0]   soft_r0, soft_r1, soft_r2, soft_r3;

    always @(posedge pl_clk) begin
        bb_s_re <= bb_re[bb_raddr];
        bb_s_im <= bb_im[bb_raddr];
        tr_s_re <= train_re[tr_raddr];
        tr_s_im <= train_im[tr_raddr];
        h_s_re  <= h_re[h_raddr];
        h_s_im  <= h_im[h_raddr];
        hs_s_re <= hs_re[hs_raddr];
        hs_s_im <= hs_im[hs_raddr];
        z_s_re  <= z_re[z_raddr];
        z_s_im  <= z_im[z_raddr];
        g_s_re  <= g_re[g_raddr];
        g_s_im  <= g_im[g_raddr];
        row_s_re <= row_re[row_raddr];
        row_s_im <= row_im[row_raddr];
        rd_rdata <= rd_mem[{shown_rd, rd_off[13:0]}];
        base_s  <= base_mem[base_raddr];
        dly_r   <= dly_mem[{shown_map, ar_hold[10:2]}];
        diff_r  <= diff_mem[{shown_map, ar_hold[10:2]}];
        base_r  <= base_ax[ar_hold[10:2]];
        img_r0  <= img0[{shown_img, ar_hold[11:2]}];
        img_r1  <= img1[{shown_img, ar_hold[11:2]}];
        img_r2  <= img2[{shown_img, ar_hold[11:2]}];
        img_r3  <= img3[{shown_img, ar_hold[11:2]}];
        soft_r0 <= soft0[{shown_soft, ar_hold[11:2]}];
        soft_r1 <= soft1[{shown_soft, ar_hold[11:2]}];
        soft_r2 <= soft2[{shown_soft, ar_hold[11:2]}];
        soft_r3 <= soft3[{shown_soft, ar_hold[11:2]}];
        if (bb_we) begin
            bb_re[bb_waddr] <= bb_wre;
            bb_im[bb_waddr] <= bb_wim;
        end
        if (h_we) begin
            h_re[h_waddr] <= h_wre;
            h_im[h_waddr] <= h_wim;
        end
        if (hs_we) begin
            hs_re[hs_waddr] <= hs_wre;
            hs_im[hs_waddr] <= hs_wim;
        end
        if (z_we) begin
            z_re[z_waddr] <= z_wre;
            z_im[z_waddr] <= z_wim;
        end
        if (g_we) begin
            g_re[g_waddr] <= g_wre;
            g_im[g_waddr] <= g_wim;
        end
        if (row_we) begin
            row_re[row_waddr] <= row_wre;
            row_im[row_waddr] <= row_wim;
        end
        if (rd_we)
            rd_mem[rd_waddr] <= rd_wdata;
        if (dly_we) begin
            dly_mem[dly_waddr] <= dly_wdata;
            diff_mem[dly_waddr] <= diff_wdata;
        end
        if (base_we) begin
            base_mem[base_waddr] <= base_wdata;
            base_ax[base_waddr] <= base_wdata;
        end
        if (img_we) begin
            case (img_lane)
                2'd0: begin
                    img0[img_waddr] <= img_wdata;
                    soft0[soft_waddr] <= img_wdata;
                end
                2'd1: begin
                    img1[img_waddr] <= img_wdata;
                    soft1[soft_waddr] <= img_wdata;
                end
                2'd2: begin
                    img2[img_waddr] <= img_wdata;
                    soft2[soft_waddr] <= img_wdata;
                end
                default: begin
                    img3[img_waddr] <= img_wdata;
                    soft3[soft_waddr] <= img_wdata;
                end
            endcase
        end
    end

    // ---------------- datapath state ----------------
    localparam [7:0] S_IDLE = 8'd0, S_CAP = 8'd1, S_MIX0 = 8'd2, S_MIX1 = 8'd3;
    localparam [7:0] S_RS = 8'd4, S_AC0 = 8'd5, S_AC1 = 8'd6, S_AC_SQ = 8'd7;
    localparam [7:0] S_AC_CMP = 8'd8, S_FDONE = 8'd9, S_GAP = 8'd10;
    localparam [7:0] S_LD0 = 8'd11, S_LD1 = 8'd12, S_FFT = 8'd13;
    localparam [7:0] S_BR0 = 8'd14, S_BR1 = 8'd15, S_BR2 = 8'd16, S_BR3 = 8'd17;
    localparam [7:0] S_IL0 = 8'd18, S_IL1 = 8'd19, S_IFFT = 8'd20;
    localparam [7:0] S_DP0 = 8'd21, S_DP1 = 8'd22, S_DP2 = 8'd23, S_DP3 = 8'd24;
    localparam [7:0] S_NRM = 8'd25, S_RT0 = 8'd26, S_RT1 = 8'd27, S_RT2 = 8'd28;
    localparam [7:0] S_RT3 = 8'd29, S_DEC_END = 8'd30, S_MAP_END = 8'd31;
    localparam [7:0] S_GFILL = 8'd32, S_RDOP0 = 8'd33, S_RDOP1 = 8'd34;
    localparam [7:0] S_RIL0 = 8'd35, S_RIL1 = 8'd36, S_RIFFT = 8'd37;
    localparam [7:0] S_RST0 = 8'd38, S_RST1 = 8'd39, S_RST2 = 8'd40, S_RD_END = 8'd41;
    localparam [7:0] S_HS_COPY0 = 8'd42, S_HS_COPY1 = 8'd43, S_HS_COPY2 = 8'd44;
    localparam [7:0] S_HS_RD = 8'd45, S_HS_WT = 8'd46, S_HS_ADD = 8'd47;

    reg [7:0]  state;
    reg [15:0] idx, ncur;
    reg [16:0] lag, best_lag, win_hi, hi_eff, body_lag;
    reg [63:0] best_mag, sq_re, sq_im;
    reg signed [31:0] acc_re, acc_im;
    reg [31:0] nco_phase;
    reg [2:0]  lane_q, rs_ph;
    reg        hold, fine_pass;
    reg [15:0] gap_n;
    reg signed [15:0] rs_re0, rs_im0;
    reg signed [32:0] pr, pi;

    reg [2:0]  sym;
    reg [9:0]  ui;
    reg [8:0]  dbin;
    reg signed [47:0] ref_re, ref_im;
    reg signed [17:0] rn_re, rn_im;
    reg [5:0]  sh;
    reg signed [53:0] p1, p2, p3, p4;
    reg [12:0] bc;
    reg [47:0] hdr;
    reg [15:0] cw, cks;
    reg [63:0] s1, s2;
    reg [31:0] pk_pwr;
    reg [9:0]  pk_bin;
    reg signed [31:0] dmax, dmin;
    reg [9:0]  dmax_bin, dmin_bin;
    reg        base_wr_l, base_use_l, used_l;
    reg [2:0]  dop, mcur;
    reg [10:0] bin;
    reg signed [31:0] dop_re, dop_im;
    reg        dp_hold, ld_hold;
    reg [15:0] rd_idx;
    reg [9:0]  fill_ui, last_pilot;
    reg [2:0]  fill_sym;

    wire [47:0] rs_prod = idx * rate_step;
    wire [15:0] rs_n    = rs_prod[47:32];
    wire [15:0] rs_n1   = (rs_n == 16'hFFFF) ? 16'hFFFF : (rs_n + 16'd1);
    wire [14:0] rs_frac = rs_prod[31:17];
    wire signed [16:0] rs_w0 = 17'sd32768 - {2'b00, rs_frac};
    wire signed [33:0] rs_sum_re = rs_re0 * rs_w0 + bb_s_re * $signed({2'b00, rs_frac});
    wire signed [33:0] rs_sum_im = rs_im0 * rs_w0 + bb_s_im * $signed({2'b00, rs_frac});
    wire [63:0] sq_sum  = sq_re + sq_im;
    wire        sq_wins = sq_sum > best_mag;
    wire [16:0] fine_lo = (best_lag > 17'd40) ? (best_lag - 17'd40) : 17'd0;

    function signed [15:0] w8_re;
        input [2:0] t;
        begin
            case (t)
                3'd0: w8_re = 16'sd32767;
                3'd1: w8_re = 16'sd23170;
                3'd2: w8_re = 16'sd0;
                3'd3: w8_re = -16'sd23170;
                3'd4: w8_re = -16'sd32767;
                3'd5: w8_re = -16'sd23170;
                3'd6: w8_re = 16'sd0;
                default: w8_re = 16'sd23170;
            endcase
        end
    endfunction
    function signed [15:0] w8_im;
        input [2:0] t;
        begin
            case (t)
                3'd0: w8_im = 16'sd0;
                3'd1: w8_im = -16'sd23170;
                3'd2: w8_im = -16'sd32767;
                3'd3: w8_im = -16'sd23170;
                3'd4: w8_im = 16'sd0;
                3'd5: w8_im = 16'sd23170;
                3'd6: w8_im = 16'sd32767;
                default: w8_im = 16'sd23170;
            endcase
        end
    endfunction
    wire [14:0] rd_wbase = w_rd ? 15'd0 : 15'd16384;
    // Column 1024 is FFT bin 0, zero excess delay. The add wraps in 11 bits.
    wire [10:0] rd_fft = rd_idx[10:0] + 11'd1024;
    // AXI reads in 0x8000..0x17FFF go to the RD map.
    wire rd_hit = (ar_hold >= 17'h8000) && (ar_hold < 17'h18000);
    wire [14:0] rd_off = ar_hold[16:2] - 15'd8192;

    // symbol-0 channel estimate: Y * (a - j b), a = +-1 from b0, b = +-1 from b1
    wire [1:0]         tb    = trbits[ui];
    wire signed [17:0] y_re  = {{2{fft_rd_re[15]}}, fft_rd_re};
    wire signed [17:0] y_im  = {{2{fft_rd_im[15]}}, fft_rd_im};
    wire signed [17:0] ya_re = tb[1] ? -y_re : y_re;
    wire signed [17:0] ya_im = tb[1] ? -y_im : y_im;
    wire signed [17:0] yb_re = tb[0] ? -y_re : y_re;
    wire signed [17:0] yb_im = tb[0] ? -y_im : y_im;
    // data symbols: z = Y * conj(Havg); hs_sum_* is the running 16-bin sum
    wire signed [35:0] zr_now = fft_rd_re * hs_s_re + fft_rd_im * hs_s_im;
    wire signed [35:0] zi_now = fft_rd_im * hs_s_re - fft_rd_re * hs_s_im;
    wire signed [21:0] hs_ext_re = {{4{h_s_re[17]}}, h_s_re};
    wire signed [21:0] hs_ext_im = {{4{h_s_im[17]}}, h_s_im};
    wire signed [21:0] hs_sum_re = hs_acc_re + hs_ext_re;
    wire signed [21:0] hs_sum_im = hs_acc_im + hs_ext_im;
    // delay profile
    wire [31:0]        pwr_now = fft_rd_re * fft_rd_re + fft_rd_im * fft_rd_im;
    wire signed [32:0] dif_now = $signed({1'b0, pwr_now}) - $signed({1'b0, base_s});
    wire signed [31:0] dif_sat = sat_diff(dif_now);
    wire [9:0]         gd_lo   = 10'd256 - {2'b0, guard};
    wire [9:0]         gd_hi   = 10'd256 + {2'b0, guard};
    wire               in_guard = ({1'b0, dbin} >= gd_lo) && ({1'b0, dbin} <= gd_hi);
    wire               dif_use = base_use_l && !in_guard;
    // common-phase rotation and slicing
    wire signed [54:0] d_re = p1 + p2;
    wire signed [54:0] d_im = p3 - p4;
    wire [54:0]        qa_f = d_re[54] ? -d_re : d_re;
    wire [54:0]        qb_f = d_im[54] ? -d_im : d_im;
    wire [38:0]        qa = qa_f[54:16];
    wire [38:0]        qb = qb_f[54:16];
    wire [1:0]         cbits = {d_re[54], d_im[54]};
    wire [11:0]        pix = (bc - 13'd48) >> 1;
    wire [15:0]        cw_next = {cw[13:0], cbits};
    wire signed [47:0] ref_sh_re = ref_re >>> sh;
    wire signed [47:0] ref_sh_im = ref_im >>> sh;

    wire [31:0] status_word = {frame_count[7:0], state,
                               cpe_zero, fit_err, baseline_valid, image_valid,
                               checksum_ok, magic_ok, map_valid,
                               cap_overflow | arm_overrun, cap_timeout, cap_gap,
                               cap_start_mm, cap_iq_mm, cap_valid, cap_complete,
                               front_valid, busy};

    always @(posedge pl_clk) begin
        if (!pl_resetn) begin
            state <= S_IDLE;
            run <= 1'b0;
            strict <= 1'b1;
            arm_reg <= 1'b0;
            arm_d <= 1'b0;
            base_req <= 1'b0;
            base_clr <= 1'b0;
            rate_step <= RATE_DEFAULT;
            mix_inc <= MIX_DEFAULT;
            lag_lo <= 17'd0;
            lag_hi <= 17'd20480;
            guard <= 8'd6;
            busy <= 1'b0;
            arm_overrun <= 1'b0;
            front_valid <= 1'b0;
            map_valid <= 1'b0;
            magic_ok <= 1'b0;
            checksum_ok <= 1'b0;
            image_valid <= 1'b0;
            soft_image_valid <= 1'b0;
            baseline_valid <= 1'b0;
            fit_err <= 1'b0;
            cpe_zero <= 1'b0;
            frame_count <= 24'd0;
            attempt_count <= 16'd0;
            magic_count <= 16'd0;
            check_count <= 16'd0;
            soft_count <= 16'd0;
            soft_pix_count <= 15'd0;
            lag_q <= 17'd0;
            coarse_q <= 17'd0;
            mag_q <= 64'd0;
            index_q <= 8'd0;
            shown_index <= 8'd0;
            count_q <= 8'd0;
            magic_q <= 16'd0;
            check_rx_q <= 16'd0;
            check_calc_q <= 16'd0;
            peak_delay_q <= 10'd0;
            peak_pwr_q <= 32'd0;
            dmax_bin_q <= 10'd0;
            dmin_bin_q <= 10'd0;
            dmax_q <= 32'sd0;
            dmin_q <= 32'sd0;
            s1_q <= 64'd0;
            s2_q <= 64'd0;
            sh_min_q <= 8'd0;
            sh_max_q <= 8'd0;
            shown_img <= 1'b0;
            shown_soft <= 1'b0;
            wimg <= 1'b1;
            wsoft <= 1'b1;
            shown_map <= 1'b0;
            wmap <= 1'b1;
            shown_rd <= 1'b0;
            w_rd <= 1'b1;
            rd_valid <= 1'b0;
            peak_dopp_q <= 8'd4;
            rd_frame_count <= 16'd0;
            cap_start <= 1'b0;
            bb_we <= 1'b0;
            h_we <= 1'b0;
            hs_we <= 1'b0;
            z_we <= 1'b0;
            g_we <= 1'b0;
            rd_we <= 1'b0;
            row_we <= 1'b0;
            dly_we <= 1'b0;
            base_we <= 1'b0;
            img_we <= 1'b0;
            fft_start <= 1'b0;
            fft_inverse <= 1'b0;
            fft_load_we <= 1'b0;
            fft_wait <= 1'b0;
            hold <= 1'b0;
            fine_pass <= 1'b0;
            s_axi_awready <= 1'b0;
            s_axi_wready <= 1'b0;
            s_axi_bvalid <= 1'b0;
            s_axi_arready <= 1'b0;
            s_axi_rvalid <= 1'b0;
            s_axi_rdata <= 32'd0;
            ar_hold <= 17'd0;
            aw_pending <= 1'b0;
            w_pending <= 1'b0;
            rd_wait <= 1'b0;
        end else begin
            arm_d <= arm_any;
            arm_reg <= 1'b0;
            base_clr <= 1'b0;
            bb_we <= 1'b0;
            h_we <= 1'b0;
            hs_we <= 1'b0;
            z_we <= 1'b0;
            g_we <= 1'b0;
            rd_we <= 1'b0;
            row_we <= 1'b0;
            dly_we <= 1'b0;
            base_we <= 1'b0;
            img_we <= 1'b0;
            cap_start <= 1'b0;
            fft_start <= 1'b0;
            fft_load_we <= 1'b0;

            // ---------------- AXI-Lite write ----------------
            // Address and data may arrive on different cycles.
            if (s_axi_awready)
                s_axi_awready <= 1'b0;
            else if (!aw_pending && !s_axi_bvalid && s_axi_awvalid)
                s_axi_awready <= 1'b1;
            if (s_axi_wready)
                s_axi_wready <= 1'b0;
            else if (!w_pending && !s_axi_bvalid && s_axi_wvalid)
                s_axi_wready <= 1'b1;
            if (s_axi_awready) begin
                aw_pending <= 1'b1;
                aw_hold <= s_axi_awaddr;
            end
            if (s_axi_wready) begin
                w_pending <= 1'b1;
                w_hold <= s_axi_wdata;
            end
            if (s_axi_bvalid && s_axi_bready)
                s_axi_bvalid <= 1'b0;
            else if (aw_pending && w_pending && !s_axi_bvalid) begin
                s_axi_bvalid <= 1'b1;
                aw_pending <= 1'b0;
                w_pending <= 1'b0;
                case (aw_hold[15:2])
                    14'd0: begin
                        run <= w_hold[0];
                        strict <= w_hold[1];
                        arm_reg <= w_hold[2];
                        if (w_hold[3])
                            base_req <= 1'b1;
                        if (w_hold[4])
                            base_clr <= 1'b1;
                    end
                    14'd3:  rate_step <= w_hold;
                    14'd4:  mix_inc <= w_hold;
                    14'd10: lag_lo <= w_hold[16:0];
                    14'd11: lag_hi <= w_hold[16:0];
                    14'd30: guard <= w_hold[7:0];
                    default: ;
                endcase
            end

            // ---------------- AXI-Lite read ----------------
            if (s_axi_rvalid && s_axi_rready)
                s_axi_rvalid <= 1'b0;
            if (!s_axi_arready && !s_axi_rvalid && !rd_wait && s_axi_arvalid) begin
                s_axi_arready <= 1'b1;
                ar_hold <= s_axi_araddr;
            end else if (s_axi_arready) begin
                s_axi_arready <= 1'b0;
                rd_wait <= 1'b1;
            end else if (rd_wait) begin
                rd_wait <= 1'b0;
                s_axi_rvalid <= 1'b1;
                if (rd_hit)
                    s_axi_rdata <= {16'd0, rd_rdata};
                else if (ar_hold[16])
                    s_axi_rdata <= 32'd0;
                else case (ar_hold[15:12])
                    4'h0: begin
                        case (ar_hold[11:2])
                            10'd0:  s_axi_rdata <= {27'd0, 1'b0, base_req, 1'b0, strict, run};
                            10'd1:  s_axi_rdata <= status_word;
                            10'd2:  s_axi_rdata <= {15'd0, lag_q};
                            10'd3:  s_axi_rdata <= rate_step;
                            10'd4:  s_axi_rdata <= mix_inc;
                            10'd5:  s_axi_rdata <= {8'd0, shown_index, 8'd0, index_q};
                            10'd6:  s_axi_rdata <= {16'd0, sh_max_q, sh_min_q};
                            10'd7:  s_axi_rdata <= {22'd0, peak_delay_q};
                            10'd8:  s_axi_rdata <= peak_pwr_q;
                            10'd9:  s_axi_rdata <= {check_rx_q, check_calc_q};
                            10'd10: s_axi_rdata <= {15'd0, lag_lo};
                            10'd11: s_axi_rdata <= {15'd0, lag_hi};
                            10'd12: s_axi_rdata <= mag_q[63:32];
                            10'd13: s_axi_rdata <= mag_q[31:0];
                            10'd14: s_axi_rdata <= {15'd0, coarse_q};
                            10'd15: s_axi_rdata <= {cap_mm_cnt, cap_gap_cnt};
                            10'd16: s_axi_rdata <= {cap_first_mm, cap_first_gap};
                            10'd17: s_axi_rdata <= {cap_start_wait, cap_beats};
                            10'd18: s_axi_rdata <= {attempt_count, frame_count[15:0]};
                            10'd19: s_axi_rdata <= {8'd0, count_q, magic_q};
                            10'd20: s_axi_rdata <= s1_q[63:32];
                            10'd21: s_axi_rdata <= s1_q[31:0];
                            10'd22: s_axi_rdata <= s2_q[63:32];
                            10'd23: s_axi_rdata <= s2_q[31:0];
                            10'd24: s_axi_rdata <= {check_count, magic_count};
                            10'd25: s_axi_rdata <= {22'd0, dmax_bin_q};
                            10'd26: s_axi_rdata <= dmax_q;
                            10'd27: s_axi_rdata <= {22'd0, dmin_bin_q};
                            10'd28: s_axi_rdata <= dmin_q;
                            10'd29: s_axi_rdata <= VERSION;
                            10'd30: s_axi_rdata <= {24'd0, guard};
                            10'd31: s_axi_rdata <= {soft_count, soft_pix_count, soft_image_valid};
                            10'd32: s_axi_rdata <= {24'd0, peak_dopp_q};
                            10'd33: s_axi_rdata <= {rd_frame_count, peak_dopp_q, rd_valid};
                            default: s_axi_rdata <= 32'd0;
                        endcase
                    end
                    4'h2: s_axi_rdata <= (ar_hold[11:2] < 10'd576)
                                         ? {6'd0, img_r3, 6'd0, img_r2, 6'd0, img_r1, 6'd0, img_r0}
                                         : 32'd0;
                    4'h3: s_axi_rdata <= (ar_hold[11:2] < 10'd576)
                                         ? {6'd0, soft_r3, 6'd0, soft_r2, 6'd0, soft_r1, 6'd0, soft_r0}
                                         : 32'd0;
                    4'h4: s_axi_rdata <= (ar_hold[11] == 1'b0) ? dly_r : 32'd0;
                    4'h5: s_axi_rdata <= (ar_hold[11] == 1'b0) ? diff_r : 32'd0;
                    4'h6: s_axi_rdata <= (ar_hold[11] == 1'b0) ? base_r : 32'd0;
                    default: s_axi_rdata <= 32'd0;
                endcase
            end

            if (base_clr) begin
                baseline_valid <= 1'b0;
                base_req <= 1'b0;
            end
            if (arm_rise && state != S_IDLE)
                arm_overrun <= 1'b1;

            // ---------------- datapath ----------------
            case (state)
                S_IDLE: begin
                    busy <= 1'b0;
                    if (run || arm_rise) begin
                        busy <= 1'b1;
                        arm_overrun <= 1'b0;
                        front_valid <= 1'b0;
                        map_valid <= 1'b0;
                        magic_ok <= 1'b0;
                        checksum_ok <= 1'b0;
                        fit_err <= 1'b0;
                        cpe_zero <= 1'b0;
                        cap_start <= 1'b1;
                        attempt_count <= attempt_count + 16'd1;
                        state <= S_CAP;
                    end
                end
                S_CAP: begin
                    if (cap_done) begin
                        if (cap_valid) begin
                            nco_phase <= 32'd0;
                            idx <= 16'd0;
                            hi_eff <= (lag_hi > MAX_LAG) ? MAX_LAG17 : lag_hi;
                            state <= S_MIX0;
                        end else begin
                            gap_n <= 16'd0;
                            state <= S_GAP;
                        end
                    end
                end

                // ---- front: mix, one NCO step per ADC sample ----
                S_MIX0: begin
                    beat_raddr <= idx[AW+2:3];
                    lane_q <= idx[2:0];
                    hold <= 1'b1;
                    state <= S_MIX1;
                end
                S_MIX1: begin
                    if (hold)
                        hold <= 1'b0;
                    else begin
                        pr = pick_lane(beat_i, lane_q) * lut_cos(nco_phase)
                           + pick_lane(beat_q, lane_q) * lut_sin(nco_phase);
                        pi = pick_lane(beat_q, lane_q) * lut_cos(nco_phase)
                           - pick_lane(beat_i, lane_q) * lut_sin(nco_phase);
                        bb_we <= 1'b1;
                        bb_waddr <= idx;
                        bb_wre <= sat33(pr >>> 15);
                        bb_wim <= sat33(pi >>> 15);
                        nco_phase <= nco_phase + mix_inc;
                        if (idx == N_CAP - 1) begin
                            rs_ph <= 3'd0;
                            state <= S_RS;
                        end else begin
                            idx <= idx + 16'd1;
                            state <= S_MIX0;
                        end
                    end
                end
                // ---- front: stretch in place, walking downward ----
                S_RS: begin
                    case (rs_ph)
                        3'd0: begin
                            bb_raddr <= rs_n;
                            rs_ph <= 3'd1;
                        end
                        3'd1: rs_ph <= 3'd2;
                        3'd2: begin
                            rs_re0 <= bb_s_re;
                            rs_im0 <= bb_s_im;
                            bb_raddr <= rs_n1;
                            rs_ph <= 3'd3;
                        end
                        3'd3: rs_ph <= 3'd4;
                        default: begin
                            bb_we <= 1'b1;
                            bb_waddr <= idx;
                            bb_wre <= sat33(rs_sum_re >>> 15);
                            bb_wim <= sat33(rs_sum_im >>> 15);
                            if (idx == 16'd0) begin
                                lag <= (lag_lo > hi_eff) ? hi_eff : lag_lo;
                                best_lag <= (lag_lo > hi_eff) ? hi_eff : lag_lo;
                                best_mag <= 64'd0;
                                ncur <= 16'd0;
                                acc_re <= 32'd0;
                                acc_im <= 32'd0;
                                fine_pass <= 1'b0;
                                state <= S_AC0;
                            end else begin
                                idx <= idx - 16'd1;
                                rs_ph <= 3'd0;
                            end
                        end
                    endcase
                end
                // ---- front: training-body correlation ----
                S_AC0: begin
                    bb_raddr <= lag[15:0] + ncur;
                    tr_raddr <= ncur[10:0];
                    hold <= 1'b1;
                    state <= S_AC1;
                end
                S_AC1: begin
                    if (hold)
                        hold <= 1'b0;
                    else begin
                        pr = bb_s_re * tr_s_re + bb_s_im * tr_s_im;
                        pi = bb_s_im * tr_s_re - bb_s_re * tr_s_im;
                        acc_re <= acc_re + sat33(pr >>> 15);
                        acc_im <= acc_im + sat33(pi >>> 15);
                        if (ncur == 16'd2047)
                            state <= S_AC_SQ;
                        else begin
                            ncur <= ncur + 16'd1;
                            state <= S_AC0;
                        end
                    end
                end
                S_AC_SQ: begin
                    sq_re <= acc_re * acc_re;
                    sq_im <= acc_im * acc_im;
                    state <= S_AC_CMP;
                end
                S_AC_CMP: begin
                    acc_re <= 32'd0;
                    acc_im <= 32'd0;
                    ncur <= 16'd0;
                    if (sq_wins) begin
                        best_mag <= sq_sum;
                        best_lag <= lag;
                    end
                    if (!fine_pass) begin
                        if (lag + 17'd2 > hi_eff) begin
                            if (sq_wins) begin
                                coarse_q <= lag;
                                lag <= (lag > 17'd40) ? (lag - 17'd40) : 17'd0;
                                win_hi <= (lag + 17'd40 > FINE_MAX) ? FINE_MAX17 : (lag + 17'd40);
                            end else begin
                                coarse_q <= best_lag;
                                lag <= fine_lo;
                                win_hi <= (best_lag + 17'd40 > FINE_MAX) ? FINE_MAX17 : (best_lag + 17'd40);
                            end
                            best_mag <= 64'd0;
                            fine_pass <= 1'b1;
                        end else
                            lag <= lag + 17'd2;
                        state <= S_AC0;
                    end else if (lag >= win_hi)
                        state <= S_FDONE;
                    else begin
                        lag <= lag + 17'd1;
                        state <= S_AC0;
                    end
                end
                S_FDONE: begin
                    lag_q <= best_lag;
                    mag_q <= best_mag;
                    body_lag <= best_lag;
                    front_valid <= 1'b1;
                    frame_count <= frame_count + 24'd1;
                    if (best_lag > FIT_MAX17) begin
                        fit_err <= 1'b1;
                        gap_n <= 16'd0;
                        state <= S_GAP;
                    end else begin
                        sym <= 3'd0;
                        ncur <= 16'd0;
                        s1 <= 64'd0;
                        s2 <= 64'd0;
                        bc <= 13'd0;
                        hdr <= 48'd0;
                        cw <= 16'd0;
                        cks <= 16'd0;
                        sh_min_q <= 8'hff;
                        sh_max_q <= 8'd0;
                        state <= S_LD0;
                    end
                end

                // ---- CP removal: load one symbol body into the FFT ----
                S_LD0: begin
                    bb_raddr <= body_lag[15:0] + {sym, 11'd0} + {2'd0, sym, 9'd0} + ncur;
                    hold <= 1'b1;
                    state <= S_LD1;
                end
                S_LD1: begin
                    if (hold)
                        hold <= 1'b0;
                    else begin
                        fft_load_we <= 1'b1;
                        fft_inverse <= 1'b0;
                        fft_load_addr <= ncur[10:0];
                        fft_load_re <= bb_s_re;
                        fft_load_im <= bb_s_im;
                        if (ncur == 16'd2047) begin
                            fft_start <= 1'b1;
                            fft_wait <= 1'b0;
                            state <= S_FFT;
                        end else begin
                            ncur <= ncur + 16'd1;
                            state <= S_LD0;
                        end
                    end
                end
                S_FFT: begin
                    // done is still 1 from the previous transform until
                    // start clears it, so wait until busy has been seen.
                    if (fft_busy)
                        fft_wait <= 1'b1;
                    if (fft_wait && fft_done && !fft_busy) begin
                        fft_wait <= 1'b0;
                        ui <= 10'd0;
                        ref_re <= 48'sd0;
                        ref_im <= 48'sd0;
                        state <= S_BR0;
                    end
                end
                // ---- per used bin: channel estimate or z = Y conj(H) ----
                S_BR0: begin
                    fft_rd_addr <= bin_of(ui);
                    h_raddr <= ui;
                    hs_raddr <= ui;
                    state <= S_BR1;
                end
                S_BR1: state <= S_BR2;
                S_BR2: state <= S_BR3;
                S_BR3: begin
                    if (sym == 3'd0) begin
                        h_we <= 1'b1;
                        h_waddr <= ui;
                        h_wre <= ya_re + yb_im;
                        h_wim <= ya_im - yb_re;
                        g_we <= 1'b1;
                        g_waddr <= {3'd0, ui};
                        g_wre <= sat22(ya_re + yb_im);
                        g_wim <= sat22(ya_im - yb_re);
                    end else begin
                        z_we <= 1'b1;
                        z_waddr <= ui;
                        z_wre <= zr_now;
                        z_wim <= zi_now;
                        if (ui[2:0] == 3'd0) begin
                            ref_re <= ref_re + zr_now;
                            ref_im <= ref_im + zi_now;
                            // Pilot bin: raw Y is the channel sample (X=1+0j).
                            g_we <= 1'b1;
                            g_waddr <= {sym, ui};
                            g_wre <= fft_rd_re;
                            g_wim <= fft_rd_im;
                        end
                    end
                    if (ui == 10'd639) begin
                        ncur <= 16'd0;
                        if (sym == 3'd0)
                            state <= S_IL0;
                        else begin
                            sh <= 6'd0;
                            state <= S_NRM;
                        end
                    end else begin
                        ui <= ui + 10'd1;
                        state <= S_BR0;
                    end
                end

                // ---- sensing: IFFT of H placed on its bins ----
                S_IL0: begin
                    used_l <= (ncur[10:0] >= 11'd1728) || (ncur[10:0] >= 11'd1 && ncur[10:0] <= 11'd320);
                    h_raddr <= (ncur[10:0] >= 11'd1728) ? (ncur[9:0] - 10'd704) : (ncur[9:0] + 10'd319);
                    hold <= 1'b1;
                    state <= S_IL1;
                end
                S_IL1: begin
                    if (hold)
                        hold <= 1'b0;
                    else begin
                        fft_load_we <= 1'b1;
                        fft_inverse <= 1'b1;
                        fft_load_addr <= ncur[10:0];
                        fft_load_re <= used_l ? sat22({h_s_re, 4'd0}) : 16'sd0;
                        fft_load_im <= used_l ? sat22({h_s_im, 4'd0}) : 16'sd0;
                        if (ncur == 16'd2047) begin
                            fft_start <= 1'b1;
                            fft_wait <= 1'b0;
                            state <= S_IFFT;
                        end else begin
                            ncur <= ncur + 16'd1;
                            state <= S_IL0;
                        end
                    end
                end
                S_IFFT: begin
                    if (fft_busy)
                        fft_wait <= 1'b1;
                    if (fft_wait && fft_done && !fft_busy) begin
                        fft_wait <= 1'b0;
                        dbin <= 9'd0;
                        pk_pwr <= 32'd0;
                        pk_bin <= 10'd0;
                        dmax <= 32'sh80000000;
                        dmin <= 32'sh7fffffff;
                        dmax_bin <= 10'd0;
                        dmin_bin <= 10'd0;
                        base_wr_l <= base_req;
                        base_use_l <= baseline_valid;
                        state <= S_DP0;
                    end
                end
                S_DP0: begin
                    fft_rd_addr <= {2'd0, dbin} + 11'd1792;
                    base_raddr <= dbin;
                    state <= S_DP1;
                end
                S_DP1: state <= S_DP2;
                S_DP2: state <= S_DP3;
                S_DP3: begin
                    dly_we <= 1'b1;
                    dly_waddr <= {wmap, dbin};
                    dly_wdata <= pwr_now;
                    diff_wdata <= base_use_l ? dif_sat : 32'sd0;
                    if (base_wr_l) begin
                        base_we <= 1'b1;
                        base_waddr <= dbin;
                        base_wdata <= pwr_now;
                    end
                    if (pwr_now > pk_pwr) begin
                        pk_pwr <= pwr_now;
                        pk_bin <= {1'b0, dbin};
                    end
                    if (dif_use && dif_sat > dmax) begin
                        dmax <= dif_sat;
                        dmax_bin <= {1'b0, dbin};
                    end
                    if (dif_use && dif_sat < dmin) begin
                        dmin <= dif_sat;
                        dmin_bin <= {1'b0, dbin};
                    end
                    if (dbin == 9'd511)
                        state <= S_MAP_END;
                    else begin
                        dbin <= dbin + 9'd1;
                        state <= S_DP0;
                    end
                end
                S_MAP_END: begin
                    shown_map <= wmap;
                    wmap <= ~wmap;
                    map_valid <= 1'b1;
                    peak_delay_q <= pk_bin;
                    peak_pwr_q <= pk_pwr;
                    dmax_q <= base_use_l ? dmax : 32'sd0;
                    dmin_q <= base_use_l ? dmin : 32'sd0;
                    dmax_bin_q <= dmax_bin;
                    dmin_bin_q <= dmin_bin;
                    if (base_wr_l) begin
                        baseline_valid <= 1'b1;
                        base_req <= 1'b0;
                    end
                    sym <= 3'd1;
                    ncur <= 16'd0;
                    state <= S_HS_COPY0;
                end

                // ---- data symbols: pilot common phase ----
                S_NRM: begin
                    if (fits18(ref_sh_re) && fits18(ref_sh_im)) begin
                        rn_re <= ref_sh_re[17:0];
                        rn_im <= ref_sh_im[17:0];
                        if (ref_re == 48'sd0 && ref_im == 48'sd0)
                            cpe_zero <= 1'b1;
                        if ({2'd0, sh} < sh_min_q)
                            sh_min_q <= {2'd0, sh};
                        if ({2'd0, sh} > sh_max_q)
                            sh_max_q <= {2'd0, sh};
                        ui <= 10'd0;
                        state <= S_RT0;
                    end else
                        sh <= sh + 6'd1;
                end
                S_RT0: begin
                    z_raddr <= ui;
                    state <= S_RT1;
                end
                S_RT1: state <= S_RT2;
                S_RT2: begin
                    p1 <= z_s_re * rn_re;
                    p2 <= z_s_im * rn_im;
                    p3 <= z_s_im * rn_re;
                    p4 <= z_s_re * rn_im;
                    state <= S_RT3;
                end
                // ---- QPSK slice, payload bits, header, checksum, pixels ----
                S_RT3: begin
                    if (is_inner(ui)) begin
                        s1 <= s1 + qa + qb;
                        s2 <= s2 + ((qa > qb) ? (qa - qb) : (qb - qa));
                        if (bc < 13'd48)
                            hdr <= {hdr[45:0], cbits};
                        else if (bc < PAY_END) begin
                            img_we <= 1'b1;
                            img_lane <= pix[1:0];
                            img_waddr <= {wimg, pix[11:2]};
                            soft_waddr <= {wsoft, pix[11:2]};
                            img_wdata <= cbits;
                            cw <= cw_next;
                            if (pix[2:0] == 3'd7)
                                cks <= cks ^ cw_next;
                        end
                        if (bc < 13'd5488)
                            bc <= bc + 13'd2;
                    end
                    if (ui == 10'd639) begin
                        if (sym == 3'd7)
                            state <= S_DEC_END;
                        else begin
                            sym <= sym + 3'd1;
                            ncur <= 16'd0;
                            state <= S_LD0;
                        end
                    end else begin
                        ui <= ui + 10'd1;
                        state <= S_RT0;
                    end
                end
                S_DEC_END: begin
                    // Header fields are latched for diagnostics even when
                    // MAGIC is wrong. The soft image was already written in
                    // S_RT3 and is published here.
                    magic_q <= hdr[47:32];
                    index_q <= hdr[31:24];
                    count_q <= hdr[23:16];
                    check_rx_q <= hdr[15:0];
                    check_calc_q <= cks;
                    s1_q <= s1;
                    s2_q <= s2;
                    soft_image_valid <= 1'b1;
                    soft_count <= soft_count + 16'd1;
                    soft_pix_count <= NPIXELS;
                    shown_soft <= wsoft;
                    wsoft <= ~wsoft;
                    if (hdr[47:32] == MAGIC_WORD && hdr[23:16] == 8'd8 && hdr[31:24] < 8'd8) begin
                        magic_ok <= 1'b1;
                        magic_count <= magic_count + 16'd1;
                        if (hdr[15:0] == cks) begin
                            checksum_ok <= 1'b1;
                            check_count <= check_count + 16'd1;
                            image_valid <= 1'b1;
                            shown_img <= wimg;
                            wimg <= ~wimg;
                            shown_index <= hdr[31:24];
                        end
                    end
                    // Build the range-Doppler map from G[sym, ui], then wait in S_GAP.
                    fill_sym <= 3'd0;
                    fill_ui <= 10'd0;
                    last_pilot <= 10'd0;
                    state <= S_GFILL;
                end

                // ---- RD map: nearest-pilot fill of non-pilot bins, symbols 1..7 ----
                S_GFILL: begin
                    if (fill_sym == 3'd0) begin
                        fill_sym <= 3'd1;
                        fill_ui <= 10'd0;
                        last_pilot <= 10'd0;
                        dp_hold <= 1'b1;
                        state <= S_GFILL;
                    end else if (dp_hold) begin
                        if (fill_ui[2:0] == 3'd0)
                            last_pilot <= fill_ui;
                        g_raddr <= {fill_sym, (fill_ui[2:0] == 3'd0) ? fill_ui : last_pilot};
                        dp_hold <= 1'b0;
                        state <= S_GFILL;
                    end else begin
                        if (fill_ui[2:0] != 3'd0) begin
                            g_we <= 1'b1;
                            g_waddr <= {fill_sym, fill_ui};
                            g_wre <= g_s_re;
                            g_wim <= g_s_im;
                        end
                        dp_hold <= 1'b1;
                        if (fill_ui == 10'd639) begin
                            if (fill_sym == 3'd7) begin
                                dop <= 3'd0;
                                bin <= 11'd0;
                                mcur <= 3'd0;
                                dop_re <= 32'd0;
                                dop_im <= 32'd0;
                                rd_best_pwr <= 16'd0;
                                rd_best_di <= 11'd0;
                                rd_best_row <= 3'd4;
                                state <= S_RDOP0;
                            end else begin
                                fill_sym <= fill_sym + 3'd1;
                                fill_ui <= 10'd0;
                                last_pilot <= 10'd0;
                                state <= S_GFILL;
                            end
                        end else begin
                            fill_ui <= fill_ui + 10'd1;
                            state <= S_GFILL;
                        end
                    end
                end

                // ---- RD map: 8-point Doppler DFT per FFT bin, one Doppler row at a time ----
                S_RDOP0: begin
                    // FFT bin to used-bin index (inverse of bin_of)
                    used_l <= (bin >= 11'd1728) || (bin >= 11'd1 && bin <= 11'd320);
                    fill_ui <= (bin >= 11'd1728) ? (bin[9:0] - 10'd1728) : (bin[9:0] + 10'd319);
                    mcur <= 3'd0;
                    dop_re <= 32'd0;
                    dop_im <= 32'd0;
                    dp_hold <= 1'b1;
                    state <= S_RDOP1;
                end
                S_RDOP1: begin
                    if (dp_hold) begin
                        g_raddr <= {mcur, fill_ui};
                        dp_hold <= 1'b0;
                    end else begin
                        if (used_l) begin
                            pr = g_s_re * w8_re((dop * mcur) & 3'd7) - g_s_im * w8_im((dop * mcur) & 3'd7);
                            pi = g_s_re * w8_im((dop * mcur) & 3'd7) + g_s_im * w8_re((dop * mcur) & 3'd7);
                            dop_re <= dop_re + sat33(pr >>> 15);
                            dop_im <= dop_im + sat33(pi >>> 15);
                        end
                        if (mcur == 3'd7) begin
                            row_we <= 1'b1;
                            row_waddr <= bin;
                            if (used_l) begin
                                row_wre <= sat33((dop_re + (used_l ? sat33(pr >>> 15) : 32'sd0)) >>> 3);
                                row_wim <= sat33((dop_im + (used_l ? sat33(pi >>> 15) : 32'sd0)) >>> 3);
                            end else begin
                                row_wre <= 16'sd0;
                                row_wim <= 16'sd0;
                            end
                            mcur <= 3'd0;
                            dop_re <= 32'd0;
                            dop_im <= 32'd0;
                            if (bin == 11'd2047) begin
                                ncur <= 16'd0;
                                fft_inverse <= 1'b1;
                                state <= S_RIL0;
                            end else begin
                                bin <= bin + 11'd1;
                                state <= S_RDOP0;
                            end
                        end else begin
                            mcur <= mcur + 3'd1;
                            g_raddr <= {mcur + 3'd1, fill_ui};
                            state <= S_RDOP1;
                        end
                    end
                end

                // ---- RD map: IFFT of one Doppler row, then store its power ----
                S_RIL0: begin
                    row_raddr <= ncur[10:0];
                    ld_hold <= 1'b1;
                    state <= S_RIL1;
                end
                S_RIL1: begin
                    if (ld_hold)
                        ld_hold <= 1'b0;
                    else begin
                        fft_load_we <= 1'b1;
                        fft_inverse <= 1'b1;
                        fft_load_addr <= ncur[10:0];
                        fft_load_re <= row_s_re;
                        fft_load_im <= row_s_im;
                        if (ncur == 16'd2047) begin
                            fft_start <= 1'b1;
                            fft_wait <= 1'b0;
                            rd_idx <= 16'd0;
                            state <= S_RIFFT;
                        end else begin
                            ncur <= ncur + 16'd1;
                            state <= S_RIL0;
                        end
                    end
                end
                S_RIFFT: begin
                    if (fft_busy)
                        fft_wait <= 1'b1;
                    if (fft_wait && fft_done && !fft_busy) begin
                        fft_wait <= 1'b0;
                        rd_idx <= 16'd0;
                        state <= S_RST0;
                    end
                end
                S_RST0: begin
                    fft_rd_addr <= rd_fft;
                    state <= S_RST1;
                end
                S_RST1: state <= S_RST2;
                S_RST2: begin
                    rd_we <= 1'b1;
                    rd_waddr <= rd_wbase + {1'b0, (dop + 3'd4), rd_idx[10:0]};
                    if (pwr_now > 32'd65535)
                        rd_wdata <= 16'hffff;
                    else
                        rd_wdata <= pwr_now[15:0];
                    if (pwr_now[15:0] > rd_best_pwr || pwr_now > 32'd65535) begin
                        rd_best_pwr <= (pwr_now > 32'd65535) ? 16'hffff : pwr_now[15:0];
                        rd_best_di <= rd_idx[10:0];
                        rd_best_row <= dop + 3'd4;
                    end
                    if (rd_idx == 16'd2047) begin
                        if (dop == 3'd7)
                            state <= S_RD_END;
                        else begin
                            dop <= dop + 3'd1;
                            bin <= 11'd0;
                            mcur <= 3'd0;
                            dop_re <= 32'd0;
                            dop_im <= 32'd0;
                            state <= S_RDOP0;
                        end
                    end else begin
                        rd_idx <= rd_idx + 16'd1;
                        state <= S_RST0;
                    end
                end
                S_RD_END: begin
                    shown_rd <= w_rd;
                    w_rd <= ~w_rd;
                    rd_valid <= 1'b1;
                    peak_dopp_q <= {5'd0, rd_best_row};
                    // PEAK_DELAY stays from the 1D profile; only the RD peak row is reported.
                    rd_frame_count <= rd_frame_count + 16'd1;
                    gap_n <= 16'd0;
                    state <= S_GAP;
                end

                S_GAP: begin
                    if (gap_n >= GAP_CYCLES) begin
                        if (run) begin
                            front_valid <= 1'b0;
                            map_valid <= 1'b0;
                            rd_valid <= 1'b0;
                            magic_ok <= 1'b0;
                            checksum_ok <= 1'b0;
                            fit_err <= 1'b0;
                            cpe_zero <= 1'b0;
                            cap_start <= 1'b1;
                            attempt_count <= attempt_count + 16'd1;
                            state <= S_CAP;
                        end else begin
                            busy <= 1'b0;
                            state <= S_IDLE;
                        end
                    end else
                        gap_n <= gap_n + 16'd1;
                end
                // ---- smooth: copy raw H, then replace bins 8..631 with a 16-bin average ----
                S_HS_COPY0: begin
                    h_raddr <= ncur[9:0];
                    state <= S_HS_COPY1;
                end
                S_HS_COPY1: state <= S_HS_COPY2;
                S_HS_COPY2: begin
                    hs_we <= 1'b1;
                    hs_waddr <= ncur[9:0];
                    hs_wre <= h_s_re;
                    hs_wim <= h_s_im;
                    if (ncur == 16'd639) begin
                        ncur <= 16'd8;
                        hs_k <= 5'd0;
                        hs_acc_re <= 22'sd0;
                        hs_acc_im <= 22'sd0;
                        state <= S_HS_RD;
                    end else begin
                        ncur <= ncur + 16'd1;
                        state <= S_HS_COPY0;
                    end
                end
                S_HS_RD: begin
                    h_raddr <= ncur[9:0] - 10'd8 + {5'd0, hs_k};
                    state <= S_HS_WT;
                end
                S_HS_WT: state <= S_HS_ADD;
                S_HS_ADD: begin
                    if (hs_k == 5'd15) begin
                        hs_we <= 1'b1;
                        hs_waddr <= ncur[9:0];
                        hs_wre <= hs_sum_re[21:4];
                        hs_wim <= hs_sum_im[21:4];
                        if (ncur == 16'd631) begin
                            ncur <= 16'd0;
                            state <= S_LD0;
                        end else begin
                            ncur <= ncur + 16'd1;
                            hs_k <= 5'd0;
                            hs_acc_re <= 22'sd0;
                            hs_acc_im <= 22'sd0;
                            state <= S_HS_RD;
                        end
                    end else begin
                        hs_acc_re <= hs_sum_re;
                        hs_acc_im <= hs_sum_im;
                        hs_k <= hs_k + 5'd1;
                        state <= S_HS_RD;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
