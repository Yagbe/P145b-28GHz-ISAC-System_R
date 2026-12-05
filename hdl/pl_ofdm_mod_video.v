// Video transmitter. Same IFFT and cyclic prefix as pl_ofdm_mod.
// MIX_INC is one step per sample: 700.03125 MHz when the samples play at
// 1.92 GS/s, and 627.23 MHz when they play at 1720.32 MS/s. Eight pictures
// are stored as frequency-domain grids. Each picture is built once, then that
// exact frame is repeated REPEATS times before the next picture. Frames are
// back to back, with no gap.
// Symbol 0 and the pilots are the same as in the pl_ofdm_mod frame. Data bins
// carry the picture. The ARM does not build the samples.

`timescale 1ns / 1ps

module pl_ofdm_mod_video #(
    parameter integer G_SSR   = 8,
    parameter integer G_BEATS = 2560
) (
    input  wire                     aclk,
    input  wire                     aresetn,
    input  wire                     enable,
    output wire [G_SSR*32-1:0]      m_axis_tdata,
    output wire                     m_axis_tvalid,
    input  wire                     m_axis_tready
);

    localparam integer MIX_INC = 1565943398;
    localparam integer N_FRAMES = 8;
    // 8192 frames is about 87 ms at 1.92 GS/s and about 97 ms at 1720.32 MS/s.
    localparam integer REPEATS = 8192;
    localparam [4:0]
        S_GSET  = 5'd0,
        S_GWAIT = 5'd1,
        S_GLOAD = 5'd2,
        S_ARM   = 5'd3,
        S_BUSY  = 5'd4,
        S_DONE  = 5'd5,
        S_RSET  = 5'd6,
        S_RW1   = 5'd7,
        S_RW2   = 5'd8,
        S_TAKE  = 5'd9,
        S_ESET  = 5'd10,
        S_EWAIT = 5'd11,
        S_EPROD = 5'd20,
        S_EMIX  = 5'd12,
        S_DIV   = 5'd13,
        S_SSET  = 5'd14,
        S_SWAIT = 5'd15,
        S_SPROD = 5'd21,
        S_SCALE = 5'd16,
        S_PACK  = 5'd17,
        S_LIVE  = 5'd18,
        S_DIVSTEP = 5'd19;

    (* ram_style = "block" *) reg signed [15:0] grid_re [0:N_FRAMES*16384-1];
    (* ram_style = "block" *) reg signed [15:0] grid_im [0:N_FRAMES*16384-1];
    reg signed [15:0] lut [0:1023];
    // Tables are loaded with $readmemh. Vivado left these RAMs at zero when
    // they were filled from a large initial block of assignments.
    initial begin
        $readmemh("C:/Users/ghali/Downloads/P145b/p145b-wideband-tx/artifacts/tx_video_re.mem", grid_re);
        $readmemh("C:/Users/ghali/Downloads/P145b/p145b-wideband-tx/artifacts/tx_video_im.mem", grid_im);
        $readmemh("C:/Users/ghali/Downloads/P145b/p145b-wideband-tx/artifacts/cos_q15_1024.mem", lut);
    end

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

    function signed [15:0] sat32;
        input signed [31:0] v;
        begin
            if (v > 32'sd32767)
                sat32 = 16'sd32767;
            else if (v < -32'sd32768)
                sat32 = -16'sd32768;
            else
                sat32 = v[15:0];
        end
    endfunction

    reg               fft_start, fft_inverse, fft_load_we;
    reg [10:0]        fft_load_addr, fft_rd_addr;
    reg signed [15:0] fft_load_re, fft_load_im;
    wire              fft_busy, fft_done;
    wire signed [15:0] fft_rd_re, fft_rd_im;

    fft2048 u_ifft (
        .clk(aclk),
        .aresetn(aresetn),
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

    (* ram_style = "block" *) reg signed [15:0] time_re [0:2047];
    (* ram_style = "block" *) reg signed [15:0] time_im [0:2047];
    (* ram_style = "block" *) reg signed [15:0] frame_re [0:20479];
    (* ram_style = "block" *) reg signed [15:0] frame_im [0:20479];
    (* ram_style = "block" *) reg [G_SSR*32-1:0] play_ram [0:N_FRAMES*G_BEATS-1];

    reg [16:0] grid_raddr;
    reg signed [15:0] grid_rd_re, grid_rd_im;
    reg [10:0] time_raddr;
    reg signed [15:0] time_rd_re, time_rd_im;
    reg [14:0] frame_raddr;
    // DONT_TOUCH holds this register at the RAM output. If it is retimed,
    // the five-block RAM cascade joins the gain multiply and fails 240 MHz.
    (* DONT_TOUCH = "yes" *) reg signed [15:0] frame_rd_re, frame_rd_im;

    reg        time_we, frame_we, play_we;
    reg [10:0] time_waddr;
    reg [14:0] frame_waddr;
    reg [14:0] play_waddr;
    reg signed [15:0] time_wre, time_wim, frame_wre, frame_wim;
    reg [G_SSR*32-1:0] play_wdata;

    always @(posedge aclk) begin
        grid_rd_re <= grid_re[grid_raddr];
        grid_rd_im <= grid_im[grid_raddr];
        time_rd_re <= time_re[time_raddr];
        time_rd_im <= time_im[time_raddr];
        frame_rd_re <= frame_re[frame_raddr];
        frame_rd_im <= frame_im[frame_raddr];
        if (time_we) begin
            time_re[time_waddr] <= time_wre;
            time_im[time_waddr] <= time_wim;
        end
        if (frame_we) begin
            frame_re[frame_waddr] <= frame_wre;
            frame_im[frame_waddr] <= frame_wim;
        end
        if (play_we)
            play_ram[play_waddr] <= play_wdata;
    end

    reg [4:0]  state;
    reg [2:0]  sym;
    reg [2:0]  vframe;
    reg [10:0] k;
    reg [11:0] n;
    reg [14:0] si;
    reg [31:0] nco_phase;
    reg [15:0] peak_abs;
    reg [31:0] scale_q16;
    reg        live;
    reg [G_SSR*32-1:0] pack;
    reg signed [15:0] sc_r_r, sc_i_r;
    (* DONT_TOUCH = "yes" *) reg signed [47:0] sc_prod_r, sc_prod_i;
    reg [63:0] div_work;
    reg [15:0] div_den;
    reg [5:0]  div_cnt;
    wire [63:0] div_shift = {div_work[62:0], 1'b0};
    wire        div_ge = (div_shift[63:32] >= div_den);
    wire [63:0] div_step = div_ge ? {div_shift[63:32] - div_den, div_shift[31:1], 1'b1} : div_shift;

    wire [14:0] frame_addr = (sym * 15'd2560) + n;
    wire [11:0] src12 = (n < 12'd512) ? (12'd1536 + n) : (n - 12'd512);
    wire [10:0] cp_src = src12[10:0];
    reg signed [15:0] cos_r, sin_r;
    wire signed [15:0] cos_now = cos_r;
    wire signed [15:0] sin_now = sin_r;
    wire signed [31:0] mix_r32 = (time_rd_re * cos_now - time_rd_im * sin_now) >>> 15;
    wire signed [31:0] mix_i32 = (time_rd_re * sin_now + time_rd_im * cos_now) >>> 15;
    // The 240 MHz DAC clock cannot fit the multiply and the peak compare
    // in one cycle. prod_* cuts that path in half.
    (* DONT_TOUCH = "yes" *) reg signed [31:0] prod_r, prod_i;
    wire signed [15:0] mix_r = sat32(prod_r);
    wire signed [15:0] mix_i = sat32(prod_i);
    wire [15:0] abs_r = mix_r[15] ? (~mix_r + 16'd1) : mix_r;
    wire [15:0] abs_i = mix_i[15] ? (~mix_i + 16'd1) : mix_i;
    wire [15:0] abs_now = (abs_r > abs_i) ? abs_r : abs_i;

    wire signed [47:0] sc_r48 = frame_rd_re * $signed(scale_q16);
    wire signed [47:0] sc_i48 = frame_rd_im * $signed(scale_q16);
    wire [255:0] beat_now = {sc_i_r, sc_r_r, pack[223:0]};

    always @(posedge aclk) begin
        if (!aresetn) begin
            state        <= S_GSET;
            sym          <= 3'd0;
            vframe       <= 3'd0;
            k            <= 11'd0;
            n            <= 12'd0;
            si           <= 15'd0;
            nco_phase    <= 32'd0;
            peak_abs     <= 16'd1;
            prod_r       <= 32'd0;
            prod_i       <= 32'd0;
            scale_q16    <= 32'd0;
            sc_prod_r    <= 48'd0;
            sc_prod_i    <= 48'd0;
            live         <= 1'b0;
            fft_start    <= 1'b0;
            fft_inverse  <= 1'b1;
            fft_load_we  <= 1'b0;
            time_we      <= 1'b0;
            frame_we     <= 1'b0;
            play_we      <= 1'b0;
            grid_raddr   <= 17'd0;
        end else begin
            fft_start   <= 1'b0;
            fft_load_we <= 1'b0;
            time_we     <= 1'b0;
            frame_we    <= 1'b0;
            play_we     <= 1'b0;
            case (state)
                S_GSET: begin
                    grid_raddr <= {vframe, sym, k};
                    state <= S_GWAIT;
                end
                S_GWAIT: state <= S_GLOAD;
                S_GLOAD: begin
                    fft_load_we   <= 1'b1;
                    fft_load_addr <= k;
                    fft_load_re   <= grid_rd_re;
                    fft_load_im   <= grid_rd_im;
                    if (k == 11'd2047) begin
                        state <= S_ARM;
                    end else begin
                        k <= k + 11'd1;
                        state <= S_GSET;
                    end
                end
                S_ARM: begin
                    fft_start <= 1'b1;
                    state <= S_BUSY;
                end
                S_BUSY: begin
                    if (fft_busy)
                        state <= S_DONE;
                end
                S_DONE: begin
                    if (fft_done) begin
                        k <= 11'd0;
                        state <= S_RSET;
                    end
                end
                S_RSET: begin
                    fft_rd_addr <= k;
                    state <= S_RW1;
                end
                S_RW1: state <= S_RW2;
                S_RW2: state <= S_TAKE;
                S_TAKE: begin
                    time_we    <= 1'b1;
                    time_waddr <= k;
                    time_wre   <= fft_rd_re;
                    time_wim   <= fft_rd_im;
                    if (k == 11'd2047) begin
                        n <= 12'd0;
                        state <= S_ESET;
                    end else begin
                        k <= k + 11'd1;
                        state <= S_RSET;
                    end
                end
                S_ESET: begin
                    time_raddr <= cp_src;
                    state <= S_EWAIT;
                end
                S_EWAIT: begin
                    cos_r <= lut_cos(nco_phase);
                    sin_r <= lut_sin(nco_phase);
                    state <= S_EPROD;
                end
                S_EPROD: begin
                    prod_r <= mix_r32;
                    prod_i <= mix_i32;
                    state <= S_EMIX;
                end
                S_EMIX: begin
                    frame_we    <= 1'b1;
                    frame_waddr <= frame_addr;
                    frame_wre   <= mix_r;
                    frame_wim   <= mix_i;
                    if (abs_now > peak_abs)
                        peak_abs <= abs_now;
                    nco_phase <= nco_phase + MIX_INC;
                    if (n == 12'd2559) begin
                        if (sym == 3'd7) begin
                            state <= S_DIV;
                        end else begin
                            sym <= sym + 3'd1;
                            k <= 11'd0;
                            state <= S_GSET;
                        end
                    end else begin
                        n <= n + 12'd1;
                        state <= S_ESET;
                    end
                end
                S_DIV: begin
                    div_work <= {32'd0, 32'd22937 << 16};
                    div_den <= peak_abs;
                    div_cnt <= 6'd32;
                    state <= S_DIVSTEP;
                end
                S_DIVSTEP: begin
                    div_work <= div_step;
                    if (div_cnt == 6'd1) begin
                        scale_q16 <= div_step[31:0];
                        si <= 15'd0;
                        state <= S_SSET;
                    end else begin
                        div_cnt <= div_cnt - 6'd1;
                    end
                end
                S_SSET: begin
                    frame_raddr <= si;
                    state <= S_SWAIT;
                end
                S_SWAIT: state <= S_SPROD;
                S_SPROD: begin
                    sc_prod_r <= sc_r48;
                    sc_prod_i <= sc_i48;
                    state <= S_SCALE;
                end
                S_SCALE: begin
                    sc_r_r <= sat32(sc_prod_r >>> 16);
                    sc_i_r <= sat32(sc_prod_i >>> 16);
                    state <= S_PACK;
                end
                S_PACK: begin
                    case (si[2:0])
                        3'd0: pack[31:0]   <= {sc_i_r, sc_r_r};
                        3'd1: pack[63:32]  <= {sc_i_r, sc_r_r};
                        3'd2: pack[95:64]  <= {sc_i_r, sc_r_r};
                        3'd3: pack[127:96] <= {sc_i_r, sc_r_r};
                        3'd4: pack[159:128] <= {sc_i_r, sc_r_r};
                        3'd5: pack[191:160] <= {sc_i_r, sc_r_r};
                        3'd6: pack[223:192] <= {sc_i_r, sc_r_r};
                        default: pack[255:224] <= {sc_i_r, sc_r_r};
                    endcase
                    if (si[2:0] == 3'd7) begin
                        play_we    <= 1'b1;
                        play_waddr <= (vframe * G_BEATS) + si[14:3];
                        play_wdata <= beat_now;
                    end
                    if (si == 15'd20479) begin
                        if (vframe == N_FRAMES - 1) begin
                            live <= 1'b1;
                            state <= S_LIVE;
                        end else begin
                            vframe    <= vframe + 3'd1;
                            sym       <= 3'd0;
                            k         <= 11'd0;
                            n         <= 12'd0;
                            nco_phase <= 32'd0;
                            peak_abs  <= 16'd1;
                            state     <= S_GSET;
                        end
                    end else begin
                        si <= si + 15'd1;
                        state <= S_SSET;
                    end
                end
                default: state <= S_LIVE;
            endcase
        end
    end

    reg [14:0]          ram_addr;
    reg [14:0]          frame_base;
    reg [14:0]          next_base;
    reg [11:0]          play_beat;
    // 17 bits, so REPEATS can go up to 131072.
    reg [16:0]          play_rep;
    reg [2:0]           play_frame;
    reg                 valid_r;
    reg                 valid_q;
    reg [G_SSR*32-1:0]  data_r;
    reg [G_SSR*32-1:0]  data_q;

    // data_q registers the block-RAM read before the DAC interface. This
    // adds one beat of latency.
    assign m_axis_tdata  = data_q;
    assign m_axis_tvalid = valid_q;

    // Each picture is stored once. Playback repeats that frame REPEATS times,
    // then steps to the next picture. The address adders are registers so the
    // 240 MHz path stays a RAM read plus a registered +1.
    always @(posedge aclk) begin
        if (!aresetn || !live) begin
            ram_addr   <= 15'd0;
            frame_base <= 15'd0;
            next_base  <= G_BEATS;
            play_beat  <= 12'd0;
            play_rep   <= 17'd0;
            play_frame <= 3'd0;
            valid_r    <= 1'b0;
            valid_q    <= 1'b0;
            data_r     <= {G_SSR*32{1'b0}};
            data_q     <= {G_SSR*32{1'b0}};
        end else begin
            valid_r <= enable;
            valid_q <= valid_r;
            data_q  <= data_r;
            if (enable && (!valid_r || m_axis_tready)) begin
                data_r <= play_ram[ram_addr];
                if (play_beat == G_BEATS - 1) begin
                    play_beat <= 12'd0;
                    if (play_rep == REPEATS - 1) begin
                        play_rep <= 17'd0;
                        if (play_frame == N_FRAMES - 1) begin
                            play_frame <= 3'd0;
                            ram_addr   <= 15'd0;
                            frame_base <= 15'd0;
                            next_base  <= G_BEATS;
                        end else begin
                            play_frame <= play_frame + 3'd1;
                            ram_addr   <= next_base;
                            frame_base <= next_base;
                            next_base  <= next_base + G_BEATS;
                        end
                    end else begin
                        play_rep <= play_rep + 13'd1;
                        ram_addr <= frame_base;
                    end
                end else begin
                    play_beat <= play_beat + 12'd1;
                    ram_addr  <= ram_addr + 15'd1;
                end
            end
        end
    end

endmodule
