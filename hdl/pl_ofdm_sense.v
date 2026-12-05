// One-frame OFDM sensing in the programmable logic.
// The ADC stream is mixed, resampled, lined up on the known symbols,
// and turned into an 8-by-512 range-Doppler map. The ARM only reads
// that map and plots it.
//
// Map word (doppler row * 512 + delay bin), power in bits [15:0].
// Delay bin 256 is the FFT-window start. Doppler row 4 is 0 Hz.
// Buffer 0 is at 0x1000. Buffer 1 is at 0x5000. Status bit 2 says which
// buffer is stable.
//
// Registers (byte address = word * 4)
//   0  CTRL        bit0 run
//   1  STATUS      0 busy  1 map_valid  2 stable buffer  3 capture was forced
//                  7:4 state  31:8 frames processed
//   2  LAG         symbol-0 body lag on the stretched grid
//   3  CFO         reads 0
//   4  PEAK_DELAY  delay bin of the strongest 0 Hz cell
//   5  PEAK_DOPP   Doppler row of the strongest cell
//   6  PEAK_PWR    power of the strongest cell
//   7  RATE_STEP   receiver/transmitter sample-rate ratio, Q32
//   8  MIX_INC     NCO step per receiver sample

module pl_ofdm_sense (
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
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME S_AXI, DATA_WIDTH 32, PROTOCOL AXI4LITE, ADDR_WIDTH 16, HAS_BURST 0, HAS_LOCK 0, HAS_PROT 0, HAS_CACHE 0, HAS_QOS 0, HAS_REGION 0" *)
    input  wire [15:0]  s_axi_awaddr,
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
    input  wire [15:0]  s_axi_araddr,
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
    assign i_axis_tready = 1'b1;
    assign q_axis_tready = 1'b1;
    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;

    // The receiver frame is 20410 samples. The transmitter frame is
    // 20480. Mix every receiver sample, then stretch onto the
    // transmitter grid. 0xFF200000 is 20410/20480. The mixer step is
    // the transmitter step times 20480/20410.
    localparam [31:0] RATE_DEFAULT = 32'hFF200000;
    localparam [31:0] MIX_DEFAULT  = 32'd1571314100;
    // 65536 samples so one 20480-sample frame always fits after the
    // lag the search finds.
    localparam integer N_CAP = 65536;
    localparam integer N_BEAT = 8192;
    localparam integer LAST_LAG = 20480;

    reg signed [15:0] lut [0:1023];
    reg signed [15:0] tw_re [0:1023];
    reg signed [15:0] tw_im [0:1023];
    reg signed [15:0] train_re [0:2047];
    reg signed [15:0] train_im [0:2047];
    reg signed [15:0] body_re [0:16383];
    reg signed [15:0] body_im [0:16383];
    reg signed [15:0] xref_re [0:16383];
    reg signed [15:0] xref_im [0:16383];
    `include "sense_tables.vh"
    initial begin
        `include "cos_q15_1024.vh"
    end

    (* ram_style = "block" *) reg [127:0] i_beat [0:8191];
    (* ram_style = "block" *) reg [127:0] q_beat [0:8191];
    (* ram_style = "block" *) reg signed [15:0] bb_re [0:65535];
    (* ram_style = "block" *) reg signed [15:0] bb_im [0:65535];
    (* ram_style = "block" *) reg signed [15:0] h_re [0:16383];
    (* ram_style = "block" *) reg signed [15:0] h_im [0:16383];
    (* ram_style = "block" *) reg signed [15:0] row_re [0:2047];
    (* ram_style = "block" *) reg signed [15:0] row_im [0:2047];
    (* ram_style = "block" *) reg [15:0] map_mem [0:8191];

    reg               run;
    reg        [31:0] rate_step;
    reg        [31:0] mix_inc;
    reg               shown;
    reg               map_valid;
    reg        [23:0] frame_count;
    reg        [15:0] lag_q;
    reg        [31:0] cfo_q;
    reg        [15:0] peak_delay_q;
    reg        [2:0]  peak_dopp_q;
    reg        [15:0] peak_pwr_q;
    reg               busy;

    reg               cap_tog_pl;
    reg               done_seen;
    (* ASYNC_REG = "TRUE" *) reg [2:0] done_sync;
    reg               done_tog_adc;
    reg               req_seen;
    (* ASYNC_REG = "TRUE" *) reg [2:0] req_sync;
    reg               cap_busy;
    reg        [12:0] i_n, q_n;
    reg               i_full, q_full;
    reg               force_cap;
    reg        [15:0] cap_wait;
    (* ASYNC_REG = "TRUE" *) reg [2:0] force_sync;
    reg               fft_wait;

    reg [127:0] beat_i, beat_q;
    reg [12:0]  beat_raddr;
    reg [2:0]   lane_q;
    reg         mix_hold, ac_hold, dp_hold, cp_hold, rot_hold, ld_hold;
    reg signed [15:0] bb_s_re, bb_s_im, tr_s_re, tr_s_im, h_s_re, h_s_im;
    reg signed [15:0] body_s_re, body_s_im;
    reg [13:0] body_raddr;
    reg [15:0]  bb_raddr;
    reg [10:0]  tr_raddr;
    reg [13:0]  h_raddr;
    reg         bb_we;
    reg [15:0]  bb_waddr;
    reg signed [15:0] bb_wre, bb_wim;
    reg         h_we;
    reg [13:0]  h_waddr;
    reg signed [15:0] h_wre, h_wim;
    reg         row_we;
    reg [10:0]  row_waddr;
    reg signed [15:0] row_wre, row_wim;
    reg signed [15:0] row_s_re, row_s_im;
    reg [10:0]  row_raddr;
    reg         map_we;
    reg [12:0]  map_waddr;
    reg [15:0]  map_wdata;
    reg [15:0]  map_rdata;

    reg [15:0]  ar_hold;
    reg [15:0]  aw_hold;
    reg [31:0]  w_hold;
    reg         aw_pending;
    reg         w_pending;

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

    // |re|^2 + |im|^2 at full 64-bit width; a 32-bit result would wrap
    // for strong correlations.
    function [63:0] mag64;
        input signed [31:0] re;
        input signed [31:0] im;
        reg signed [63:0] rr, ii;
        begin
            rr = re * re;
            ii = im * im;
            mag64 = rr + ii;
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

    function [15:0] clip_addr;
        input signed [17:0] a;
        begin
            if (a < 0)
                clip_addr = 16'd0;
            else if (a > 18'sd65535)
                clip_addr = 16'd65535;
            else
                clip_addr = a[15:0];
        end
    endfunction

    function signed [15:0] pick_lane;
        input [127:0] word;
        input [2:0] lane;
        begin
            pick_lane = word[lane * 16 +: 16];
        end
    endfunction

    // Capture 8192 beats on the ADC clock. I and Q are separate converters,
    // so their tvalid pins do not have to be high on the same clock.
    // If the capture is not done 65535 clocks after it starts, force_cap
    // stores a beat on every clock so the capture always finishes.
    always @(posedge adc_clk) begin
        if (!adc_resetn) begin
            req_sync     <= 3'b000;
            req_seen     <= 1'b0;
            cap_busy     <= 1'b0;
            i_n          <= 13'd0;
            q_n          <= 13'd0;
            i_full       <= 1'b0;
            q_full       <= 1'b0;
            force_cap    <= 1'b0;
            cap_wait     <= 16'd0;
            done_tog_adc <= 1'b0;
        end else begin
            req_sync <= {req_sync[1:0], cap_tog_pl};
            if (!cap_busy) begin
                if (req_sync[2] != req_seen) begin
                    req_seen  <= req_sync[2];
                    cap_busy  <= 1'b1;
                    i_n       <= 13'd0;
                    q_n       <= 13'd0;
                    i_full    <= 1'b0;
                    q_full    <= 1'b0;
                    force_cap <= 1'b0;
                    cap_wait  <= 16'd0;
                end
            end else begin
                if (!force_cap) begin
                    if (cap_wait == 16'hfffe)
                        force_cap <= 1'b1;
                    else
                        cap_wait <= cap_wait + 16'd1;
                end
                if (!i_full && (i_axis_tvalid || force_cap)) begin
                    i_beat[i_n[12:0]] <= i_axis_tdata;
                    if (i_n == N_BEAT - 1)
                        i_full <= 1'b1;
                    else
                        i_n <= i_n + 13'd1;
                end
                if (!q_full && (q_axis_tvalid || force_cap)) begin
                    q_beat[q_n[12:0]] <= q_axis_tdata;
                    if (q_n == N_BEAT - 1)
                        q_full <= 1'b1;
                    else
                        q_n <= q_n + 13'd1;
                end
                if (i_full && q_full) begin
                    cap_busy     <= 1'b0;
                    done_tog_adc <= ~done_tog_adc;
                end
            end
        end
    end

    always @(posedge pl_clk) begin
        beat_i  <= i_beat[beat_raddr];
        beat_q  <= q_beat[beat_raddr];
        bb_s_re <= bb_re[bb_raddr];
        bb_s_im <= bb_im[bb_raddr];
        tr_s_re <= train_re[tr_raddr];
        tr_s_im <= train_im[tr_raddr];
        body_s_re <= body_re[body_raddr];
        body_s_im <= body_im[body_raddr];
        h_s_re  <= h_re[h_raddr];
        h_s_im  <= h_im[h_raddr];
        row_s_re <= row_re[row_raddr];
        row_s_im <= row_im[row_raddr];
        if (bb_we) begin
            bb_re[bb_waddr] <= bb_wre;
            bb_im[bb_waddr] <= bb_wim;
        end
        if (h_we) begin
            h_re[h_waddr] <= h_wre;
            h_im[h_waddr] <= h_wim;
        end
        if (row_we) begin
            row_re[row_waddr] <= row_wre;
            row_im[row_waddr] <= row_wim;
        end
        if (map_we)
            map_mem[map_waddr] <= map_wdata;
        if (ar_hold[15:2] >= 14'd1024 && (ar_hold[15:2] - 14'd1024) < 14'd8192)
            map_rdata <= map_mem[ar_hold[15:2] - 14'd1024];
    end

    reg        fft_start, fft_inverse, fft_load_we;
    reg [10:0] fft_load_addr, fft_rd_addr;
    reg signed [15:0] fft_load_re, fft_load_im;
    wire       fft_busy, fft_done;
    wire signed [15:0] fft_rd_re, fft_rd_im;

    fft2048 u_fft (
        .clk(pl_clk),
        .aresetn(pl_resetn),
        .start(fft_start),
        .inverse(fft_inverse),
        .load_we(fft_load_we),
        .load_addr(fft_load_addr),
        .load_re(fft_load_re),
        .load_im(fft_load_im),
        .busy(fft_busy),
        .done(fft_done),
        .rd_addr(fft_rd_addr),
        .rd_re(fft_rd_re),
        .rd_im(fft_rd_im)
    );

    localparam S_IDLE = 0, S_CAP = 1, S_MIX0 = 2, S_MIX1 = 3;
    localparam S_AC0 = 4, S_AC1 = 5, S_AC_END = 6;
    localparam S_CP0 = 7, S_CP1 = 8, S_CP2 = 9, S_CORD = 10;
    localparam S_ROT0 = 11, S_ROT1 = 12;
    localparam S_LD0 = 13, S_LD1 = 14, S_FFT = 15, S_HRD = 16, S_HWR = 17;
    localparam S_DP0 = 18, S_DP1 = 19, S_IL0 = 20, S_IL1 = 21, S_IFFT = 22;
    localparam S_ST0 = 23, S_ST1 = 24, S_ST2 = 25, S_COMMIT = 26, S_GAP = 27;

    reg [4:0]  state;
    reg [15:0] idx;
    reg [15:0] ncur;
    reg [15:0] lag;
    reg [15:0] best_lag;
    reg [63:0] best_mag;
    reg signed [31:0] acc_re, acc_im;
    reg signed [31:0] cp_re_acc, cp_im_acc;
    reg signed [15:0] hold_re, hold_im;
    reg [47:0] src_phase;
    reg [31:0] nco_phase;
    reg [31:0] cfo_inc;
    reg [31:0] cord_z;
    reg signed [32:0] cord_x, cord_y;
    reg [3:0]  cord_i;
    reg        cord_flip;
    reg [2:0]  sym;
    reg [2:0]  dop;
    reg [10:0] bin;
    reg [2:0]  mcur;
    reg signed [31:0] dop_re, dop_im;
    reg [15:0] gap;
    reg [15:0] win_lo, win_hi;
    reg [31:0] best_pwr;
    reg [9:0]  best_di;
    reg [2:0]  best_row;
    reg [15:0] zrow_pwr;
    reg [9:0]  zrow_di;
    reg        arm_d;
    reg        fine_pass;
    reg        rd_wait;
    reg [15:0] origin;
    reg [15:0] body_lag;
    reg signed [7:0] off;
    reg signed [7:0] best_off;
    reg signed [7:0] sym_off0, sym_off1, sym_off2, sym_off3;
    reg signed [7:0] sym_off4, sym_off5, sym_off6, sym_off7;
    reg signed [31:0] h_sum_re, h_sum_im;
    reg [63:0] sq_re, sq_im;
    reg        mag_ph;
    wire [63:0] sq_sum = sq_re + sq_im;
    wire        sq_wins = sq_sum > best_mag;
    reg signed [15:0] rs_re0, rs_im0;
    reg [2:0]  rs_ph;
    wire [47:0] rs_prod = idx * rate_step;
    wire [15:0] rs_n = rs_prod[47:32];
    wire [15:0] rs_n1 = (rs_n == 16'hFFFF) ? 16'hFFFF : (rs_n + 16'd1);
    wire [14:0] rs_frac = rs_prod[31:17];
    wire signed [16:0] rs_w0 = 17'sd32768 - {2'b00, rs_frac};
    wire signed [33:0] rs_sum_re = rs_re0 * rs_w0 + bb_s_re * $signed({2'b00, rs_frac});
    wire signed [33:0] rs_sum_im = rs_im0 * rs_w0 + bb_s_im * $signed({2'b00, rs_frac});

    function signed [7:0] sym_off_at;
        input [2:0] s;
        begin
            case (s)
                3'd0: sym_off_at = sym_off0;
                3'd1: sym_off_at = sym_off1;
                3'd2: sym_off_at = sym_off2;
                3'd3: sym_off_at = sym_off3;
                3'd4: sym_off_at = sym_off4;
                3'd5: sym_off_at = sym_off5;
                3'd6: sym_off_at = sym_off6;
                default: sym_off_at = sym_off7;
            endcase
        end
    endfunction

    wire arm_rise = arm & ~arm_d;
    wire [15:0] src_now = src_phase[47:32];
    wire [12:0] map_base = shown ? 13'd0 : 13'd4096;
    wire [11:0] nat = {3'd0, idx[8:0], 2'b00} - 12'd1024;
    wire signed [32:0] p_re64 = fft_rd_re * fft_rd_re;
    wire signed [32:0] p_im64 = fft_rd_im * fft_rd_im;
    wire [31:0] pwr_now = p_re64[31:0] + p_im64[31:0];

    reg signed [15:0] yr, yi;
    reg signed [32:0] pr, pi;

    always @(posedge pl_clk) begin
        if (!pl_resetn) begin
            state <= S_IDLE;
            run <= 1'b0;
            rate_step <= RATE_DEFAULT;
            mix_inc <= MIX_DEFAULT;
            shown <= 1'b0;
            map_valid <= 1'b0;
            frame_count <= 24'd0;
            busy <= 1'b0;
            cap_tog_pl <= 1'b0;
            done_sync <= 3'b000;
            done_seen <= 1'b0;
            force_sync <= 3'b000;
            fft_wait <= 1'b0;
            mix_hold <= 1'b0;
            ac_hold <= 1'b0;
            dp_hold <= 1'b0;
            cp_hold <= 1'b0;
            rot_hold <= 1'b0;
            ld_hold <= 1'b0;
            rs_ph <= 3'd0;
            bb_we <= 1'b0;
            h_we <= 1'b0;
            row_we <= 1'b0;
            map_we <= 1'b0;
            fft_start <= 1'b0;
            fft_load_we <= 1'b0;
            arm_d <= 1'b0;
            s_axi_awready <= 1'b0;
            s_axi_wready <= 1'b0;
            s_axi_bvalid <= 1'b0;
            s_axi_arready <= 1'b0;
            s_axi_rvalid <= 1'b0;
            s_axi_rdata <= 32'd0;
            aw_pending <= 1'b0;
            w_pending <= 1'b0;
            rd_wait <= 1'b0;
            fine_pass <= 1'b0;
        end else begin
            done_sync <= {done_sync[1:0], done_tog_adc};
            force_sync <= {force_sync[1:0], force_cap};
            arm_d <= arm;
            bb_we <= 1'b0;
            h_we <= 1'b0;
            row_we <= 1'b0;
            map_we <= 1'b0;
            fft_start <= 1'b0;
            fft_load_we <= 1'b0;

            // AXI-Lite write. Address and data can arrive on different
            // clocks, so each is latched on its own before the response.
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
                if (aw_hold[15:2] == 14'd0)
                    run <= w_hold[0];
                else if (aw_hold[15:2] == 14'd7)
                    rate_step <= w_hold;
                else if (aw_hold[15:2] == 14'd8)
                    mix_inc <= w_hold;
            end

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
                if (ar_hold[15:12] == 4'd0) begin
                    case (ar_hold[7:2])
                        6'd0: s_axi_rdata <= {31'd0, run};
                        6'd1: s_axi_rdata <= {frame_count, state[3:0], force_sync[2], shown, map_valid, busy};
                        6'd2: s_axi_rdata <= {16'd0, lag_q};
                        6'd3: s_axi_rdata <= cfo_q;
                        6'd4: s_axi_rdata <= {16'd0, peak_delay_q};
                        6'd5: s_axi_rdata <= {29'd0, peak_dopp_q};
                        6'd6: s_axi_rdata <= {16'd0, peak_pwr_q};
                        6'd7: s_axi_rdata <= rate_step;
                        6'd8: s_axi_rdata <= mix_inc;
                        default: s_axi_rdata <= 32'd0;
                    endcase
                end else begin
                    s_axi_rdata <= {16'd0, map_rdata};
                end
            end

            case (state)
                S_IDLE: begin
                    busy <= 1'b0;
                    if (run || arm_rise) begin
                        busy <= 1'b1;
                        cap_tog_pl <= ~cap_tog_pl;
                        done_seen <= done_sync[2];
                        state <= S_CAP;
                    end
                end
                S_CAP: begin
                    if (done_sync[2] != done_seen) begin
                        src_phase <= 48'd0;
                        nco_phase <= 32'd0;
                        idx <= 16'd0;
                        state <= S_MIX0;
                    end
                end
                S_MIX0: begin
                    // One mixer step per receiver sample. The stretch
                    // below puts those samples on the transmitter grid.
                    beat_raddr <= idx[15:3];
                    lane_q <= idx[2:0];
                    mix_hold <= 1'b1;
                    state <= S_MIX1;
                end
                S_MIX1: begin
                    // The beat RAM answers on the next clock. mix_hold
                    // burns that clock so the lane matches the beat.
                    if (mix_hold) begin
                        mix_hold <= 1'b0;
                    end else begin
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
                        idx <= N_CAP - 1;
                        rs_ph <= 3'd0;
                        state <= 5'd31;
                    end else begin
                        idx <= idx + 16'd1;
                        state <= S_MIX0;
                    end
                    end
                end
                // Walk the output index downward so each new sample is
                // written after the two receiver samples it reads.
                5'd31: begin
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
                                lag <= 16'd0;
                                ncur <= 16'd0;
                                best_mag <= 64'd0;
                                best_lag <= 16'd0;
                                fine_pass <= 1'b0;
                                acc_re <= 32'd0;
                                acc_im <= 32'd0;
                                state <= S_AC0;
                            end else begin
                                idx <= idx - 16'd1;
                                rs_ph <= 3'd0;
                            end
                        end
                    endcase
                end
                S_AC0: begin
                    bb_raddr <= lag + ncur;
                    tr_raddr <= ncur[10:0];
                    ac_hold <= 1'b1;
                    state <= S_AC1;
                end
                S_AC1: begin
                    if (ac_hold) begin
                        ac_hold <= 1'b0;
                    end else begin
                    pr = bb_s_re * tr_s_re + bb_s_im * tr_s_im;
                    pi = bb_s_im * tr_s_re - bb_s_re * tr_s_im;
                    acc_re <= acc_re + sat33(pr >>> 15);
                    acc_im <= acc_im + sat33(pi >>> 15);
                    if (ncur == 16'd2047)
                        state <= S_AC_END;
                    else begin
                        ncur <= ncur + 16'd1;
                        state <= S_AC0;
                    end
                    end
                end
                S_AC_END: begin
                    if (mag64(acc_re, acc_im) > best_mag) begin
                        best_mag <= mag64(acc_re, acc_im);
                        best_lag <= lag;
                    end
                    acc_re <= 32'd0;
                    acc_im <= 32'd0;
                    ncur <= 16'd0;
                    if (!fine_pass) begin
                        // Coarse pass in steps of 2, since the correlation
                        // peak is only about 3 samples wide.
                        if (lag + 16'd2 > LAST_LAG) begin
                            if (mag64(acc_re, acc_im) > best_mag) begin
                                win_lo <= (lag > 16'd40) ? (lag - 16'd40) : 16'd0;
                                win_hi <= lag + 16'd40;
                                lag <= (lag > 16'd40) ? (lag - 16'd40) : 16'd0;
                            end else begin
                                win_lo <= (best_lag > 16'd40) ? (best_lag - 16'd40) : 16'd0;
                                win_hi <= best_lag + 16'd40;
                                lag <= (best_lag > 16'd40) ? (best_lag - 16'd40) : 16'd0;
                            end
                            ncur <= 16'd0;
                            best_mag <= 64'd0;
                            acc_re <= 32'd0;
                            acc_im <= 32'd0;
                            fine_pass <= 1'b1;
                            state <= S_AC0;
                        end else begin
                            lag <= lag + 16'd2;
                            state <= S_AC0;
                        end
                    end else if (lag >= win_hi) begin
                        // The winning lag is the first sample of the symbol
                        // body. The cyclic prefix is the 512 samples before it.
                        if (mag64(acc_re, acc_im) > best_mag)
                            body_lag <= lag;
                        else
                            body_lag <= best_lag;
                        sym <= 3'd0;
                        off <= -8'sd32;
                        best_off <= 8'sd0;
                        best_mag <= 64'd0;
                        acc_re <= 32'd0;
                        acc_im <= 32'd0;
                        ncur <= 16'd0;
                        h_sum_re <= 32'd0;
                        h_sum_im <= 32'd0;
                        state <= S_CP0;
                    end else begin
                        lag <= lag + 16'd1;
                        state <= S_AC0;
                    end
                end
                // Slide this symbol across +-32 samples of its own known body.
                S_CP0: begin
                    bb_raddr <= clip_addr($signed({2'b0, body_lag})
                        + $signed({15'd0, sym}) * 18'sd2560
                        + $signed(off)
                        + $signed({7'd0, ncur[10:0]}));
                    body_raddr <= {sym, ncur[10:0]};
                    cp_hold <= 1'b1;
                    state <= S_CP1;
                end
                S_CP1: begin
                    if (cp_hold) begin
                        cp_hold <= 1'b0;
                    end else begin
                    pr = bb_s_re * body_s_re + bb_s_im * body_s_im;
                    pi = bb_s_im * body_s_re - bb_s_re * body_s_im;
                    if (ncur == 16'd2047) begin
                        // Park the last product in the accumulator. The
                        // square is the next clock, so it does not sit on
                        // top of this multiply.
                        acc_re <= acc_re + sat33(pr >>> 15);
                        acc_im <= acc_im + sat33(pi >>> 15);
                        mag_ph <= 1'b0;
                        state <= S_CP2;
                    end else begin
                        acc_re <= acc_re + sat33(pr >>> 15);
                        acc_im <= acc_im + sat33(pi >>> 15);
                        ncur <= ncur + 16'd1;
                        state <= S_CP0;
                    end
                    end
                end
                // Square the parked accumulator, then compare on the
                // following clock. Each clock is one multiply or one add.
                S_CP2: begin
                    if (!mag_ph) begin
                        sq_re <= acc_re * acc_re;
                        sq_im <= acc_im * acc_im;
                        mag_ph <= 1'b1;
                    end else begin
                        mag_ph <= 1'b0;
                        if (sq_wins) begin
                            best_mag <= sq_sum;
                            best_off <= off;
                        end
                        acc_re <= 32'd0;
                        acc_im <= 32'd0;
                        ncur <= 16'd0;
                        if (off == 8'sd32) begin
                            case (sym)
                                3'd0: sym_off0 <= sq_wins ? off : best_off;
                                3'd1: sym_off1 <= sq_wins ? off : best_off;
                                3'd2: sym_off2 <= sq_wins ? off : best_off;
                                3'd3: sym_off3 <= sq_wins ? off : best_off;
                                3'd4: sym_off4 <= sq_wins ? off : best_off;
                                3'd5: sym_off5 <= sq_wins ? off : best_off;
                                3'd6: sym_off6 <= sq_wins ? off : best_off;
                                default: sym_off7 <= sq_wins ? off : best_off;
                            endcase
                            if (sym == 3'd7) begin
                                sym <= 3'd0;
                                h_sum_re <= 32'd0;
                                h_sum_im <= 32'd0;
                                fft_inverse <= 1'b0;
                                state <= S_LD0;
                            end else begin
                                sym <= sym + 3'd1;
                                off <= -8'sd32;
                                best_off <= 8'sd0;
                                best_mag <= 64'd0;
                                state <= S_CP0;
                            end
                        end else begin
                            off <= off + 8'sd1;
                            state <= S_CP0;
                        end
                    end
                end
                // Angle of this symbol's channel sum. One phasor for every bin.
                S_CORD: begin
                    if (cord_y >= 0) begin
                        cord_x <= cord_x + (cord_y >>> cord_i);
                        cord_y <= cord_y - (cord_x >>> cord_i);
                        cord_z <= cord_z + cordic_atan(cord_i);
                        nco_phase <= cord_flip ? (cord_z + cordic_atan(cord_i) + 32'h80000000) : (cord_z + cordic_atan(cord_i));
                    end else begin
                        cord_x <= cord_x - (cord_y >>> cord_i);
                        cord_y <= cord_y + (cord_x >>> cord_i);
                        cord_z <= cord_z - cordic_atan(cord_i);
                        nco_phase <= cord_flip ? (cord_z - cordic_atan(cord_i) + 32'h80000000) : (cord_z - cordic_atan(cord_i));
                    end
                    if (cord_i == 4'd15) begin
                        cfo_inc <= 32'd0;
                        idx <= 16'd0;
                        state <= S_ROT0;
                    end else
                        cord_i <= cord_i + 4'd1;
                end
                S_ROT0: begin
                    h_raddr <= {sym, idx[10:0]};
                    rot_hold <= 1'b1;
                    state <= S_ROT1;
                end
                S_ROT1: begin
                    if (rot_hold) begin
                        rot_hold <= 1'b0;
                    end else begin
                    pr = h_s_re * lut_cos(nco_phase) + h_s_im * lut_sin(nco_phase);
                    pi = h_s_im * lut_cos(nco_phase) - h_s_re * lut_sin(nco_phase);
                    h_we <= 1'b1;
                    h_waddr <= {sym, idx[10:0]};
                    h_wre <= sat33(pr >>> 15);
                    h_wim <= sat33(pi >>> 15);
                    if (idx == 16'd2047) begin
                        if (sym == 3'd7) begin
                            dop <= 3'd0;
                            bin <= 11'd0;
                            mcur <= 3'd0;
                            dop_re <= 32'd0;
                            dop_im <= 32'd0;
                            best_pwr <= 32'd0;
                            best_di <= 10'd0;
                            best_row <= 3'd0;
                            zrow_pwr <= 16'd0;
                            zrow_di <= 10'd0;
                            state <= S_DP0;
                        end else begin
                            sym <= sym + 3'd1;
                            ncur <= 16'd0;
                            h_sum_re <= 32'd0;
                            h_sum_im <= 32'd0;
                            state <= S_LD0;
                        end
                    end else begin
                        idx <= idx + 16'd1;
                        state <= S_ROT0;
                    end
                    end
                end
                S_LD0: begin
                    bb_raddr <= clip_addr($signed({2'b0, body_lag})
                        + $signed({15'd0, sym}) * 18'sd2560
                        + $signed(sym_off_at(sym))
                        + $signed({7'd0, ncur[10:0]}));
                    ld_hold <= 1'b1;
                    state <= S_LD1;
                end
                S_LD1: begin
                    if (ld_hold) begin
                        ld_hold <= 1'b0;
                    end else begin
                    fft_load_we <= 1'b1;
                    fft_load_addr <= ncur[10:0];
                    fft_load_re <= bb_s_re;
                    fft_load_im <= bb_s_im;
                    if (ncur == 16'd2047) begin
                        fft_start <= 1'b1;
                        fft_wait <= 1'b0;
                        bin <= 11'd0;
                        state <= S_FFT;
                    end else begin
                        ncur <= ncur + 16'd1;
                        state <= S_LD0;
                    end
                    end
                end
                S_FFT: begin
                    // done stays 1 from the previous transform until this
                    // start clears it. Wait until busy has been seen, or
                    // that old done looks like this transform already finished.
                    if (fft_busy)
                        fft_wait <= 1'b1;
                    if (fft_wait && fft_done && !fft_busy) begin
                        fft_wait <= 1'b0;
                        bin <= 11'd0;
                        state <= S_HRD;
                    end
                end
                S_HRD: begin
                    fft_rd_addr <= bin;
                    state <= S_HWR;
                end
                S_HWR: begin
                    state <= 5'd28;
                end
                5'd28: begin
                    state <= 5'd30;
                end
                5'd30: begin
                    pr = fft_rd_re * xref_re[{sym, bin}] - fft_rd_im * xref_im[{sym, bin}];
                    pi = fft_rd_re * xref_im[{sym, bin}] + fft_rd_im * xref_re[{sym, bin}];
                    h_we <= 1'b1;
                    h_waddr <= {sym, bin};
                    // The FFT output is already scaled by 1/2048, so shift by
                    // 12 instead of 15 to keep weak returns above a few counts
                    // while still fitting in 16 bits.
                    h_wre <= sat33(pr >>> 12);
                    h_wim <= sat33(pi >>> 12);
                    h_sum_re <= h_sum_re + sat33(pr >>> 12);
                    h_sum_im <= h_sum_im + sat33(pi >>> 12);
                    if (bin == 11'd2047) begin
                        // Include this last bin. h_sum still holds the sum of the earlier bins.
                        if ((h_sum_re + sat33(pr >>> 12)) < 0) begin
                            cord_flip <= 1'b1;
                            cord_x <= -(h_sum_re + sat33(pr >>> 12));
                            cord_y <= -(h_sum_im + sat33(pi >>> 12));
                        end else begin
                            cord_flip <= 1'b0;
                            cord_x <= h_sum_re + sat33(pr >>> 12);
                            cord_y <= h_sum_im + sat33(pi >>> 12);
                        end
                        cord_z <= 32'd0;
                        cord_i <= 4'd0;
                        state <= S_CORD;
                    end else begin
                        bin <= bin + 11'd1;
                        state <= S_HRD;
                    end
                end
                S_DP0: begin
                    h_raddr <= {mcur, bin};
                    dp_hold <= 1'b1;
                    state <= S_DP1;
                end
                S_DP1: begin
                    if (dp_hold) begin
                        dp_hold <= 1'b0;
                    end else begin
                    pr = h_s_re * w8_re((dop * mcur) & 3'd7) - h_s_im * w8_im((dop * mcur) & 3'd7);
                    pi = h_s_re * w8_im((dop * mcur) & 3'd7) + h_s_im * w8_re((dop * mcur) & 3'd7);
                    dop_re <= dop_re + sat33(pr >>> 15);
                    dop_im <= dop_im + sat33(pi >>> 15);
                    if (mcur == 3'd7) begin
                        row_we <= 1'b1;
                        row_waddr <= bin;
                        row_wre <= sat33((dop_re + sat33(pr >>> 15)) >>> 3);
                        row_wim <= sat33((dop_im + sat33(pi >>> 15)) >>> 3);
                        mcur <= 3'd0;
                        dop_re <= 32'd0;
                        dop_im <= 32'd0;
                        if (bin == 11'd2047) begin
                            ncur <= 16'd0;
                            fft_inverse <= 1'b1;
                            state <= S_IL0;
                        end else begin
                            bin <= bin + 11'd1;
                            state <= S_DP0;
                        end
                    end else begin
                        mcur <= mcur + 3'd1;
                        state <= S_DP0;
                    end
                    end
                end
                S_IL0: begin
                    row_raddr <= ncur[10:0];
                    ld_hold <= 1'b1;
                    state <= S_IL1;
                end
                S_IL1: begin
                    if (ld_hold) begin
                        ld_hold <= 1'b0;
                    end else begin
                    fft_load_we <= 1'b1;
                    fft_inverse <= 1'b1;
                    fft_load_addr <= ncur[10:0];
                    fft_load_re <= row_s_re;
                    fft_load_im <= row_s_im;
                    if (ncur == 16'd2047) begin
                        fft_start <= 1'b1;
                        fft_wait <= 1'b0;
                        idx <= 16'd0;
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
                        idx <= 16'd0;
                        state <= S_ST0;
                    end
                end
                S_ST0: begin
                    fft_rd_addr <= nat[10:0];
                    state <= S_ST1;
                end
                S_ST1: begin
                    state <= 5'd29;
                end
                5'd29: begin
                    state <= S_ST2;
                end
                S_ST2: begin
                    map_we <= 1'b1;
                    map_waddr <= map_base + ({(dop + 3'd4), 9'd0}) + idx[8:0];
                    if (pwr_now > 32'd65535)
                        map_wdata <= 16'hffff;
                    else
                        map_wdata <= pwr_now[15:0];
                    if (pwr_now > best_pwr) begin
                        best_pwr <= pwr_now;
                        best_di <= idx[9:0];
                        best_row <= dop + 3'd4;
                    end
                    if ((dop + 3'd4) == 3'd4 && pwr_now > {16'd0, zrow_pwr}) begin
                        zrow_pwr <= (pwr_now > 32'd65535) ? 16'hffff : pwr_now[15:0];
                        zrow_di <= idx[9:0];
                    end
                    if (idx == 16'd511) begin
                        if (dop == 3'd7)
                            state <= S_COMMIT;
                        else begin
                            dop <= dop + 3'd1;
                            bin <= 11'd0;
                            mcur <= 3'd0;
                            dop_re <= 32'd0;
                            dop_im <= 32'd0;
                            state <= S_DP0;
                        end
                    end else begin
                        idx <= idx + 16'd1;
                        state <= S_ST0;
                    end
                end
                S_COMMIT: begin
                    lag_q <= body_lag;
                    cfo_q <= cfo_inc;
                    peak_delay_q <= {6'd0, zrow_di};
                    peak_dopp_q <= best_row;
                    peak_pwr_q <= best_pwr[15:0];
                    shown <= ~shown;
                    map_valid <= 1'b1;
                    frame_count <= frame_count + 24'd1;
                    gap <= 16'd0;
                    state <= S_GAP;
                end
                S_GAP: begin
                    if (gap == 16'd20000) begin
                        if (run) begin
                            cap_tog_pl <= ~cap_tog_pl;
                            done_seen <= done_sync[2];
                            state <= S_CAP;
                        end else begin
                            busy <= 1'b0;
                            state <= S_IDLE;
                        end
                    end else
                        gap <= gap + 16'd1;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    function [31:0] cordic_atan;
        input [3:0] i;
        begin
            case (i)
                4'd0: cordic_atan = 32'd536870912;
                4'd1: cordic_atan = 32'd316933406;
                4'd2: cordic_atan = 32'd167458907;
                4'd3: cordic_atan = 32'd85004756;
                4'd4: cordic_atan = 32'd42667331;
                4'd5: cordic_atan = 32'd21354465;
                4'd6: cordic_atan = 32'd10679838;
                4'd7: cordic_atan = 32'd5340245;
                4'd8: cordic_atan = 32'd2670163;
                4'd9: cordic_atan = 32'd1335087;
                4'd10: cordic_atan = 32'd667544;
                4'd11: cordic_atan = 32'd333772;
                4'd12: cordic_atan = 32'd166886;
                4'd13: cordic_atan = 32'd83443;
                4'd14: cordic_atan = 32'd41722;
                default: cordic_atan = 32'd20861;
            endcase
        end
    endfunction
endmodule
