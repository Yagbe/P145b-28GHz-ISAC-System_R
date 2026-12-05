// 2048-point radix-2 DIT FFT. One butterfly at a time.
// Each stage shifts right by one, so a forward transform equals numpy.fft / 2048.
// inverse conjugates the load and the readback, which makes this an IFFT.

module fft2048 (
    input  wire               clk,
    input  wire               aresetn,
    input  wire               start,
    input  wire               inverse,
    input  wire               load_we,
    input  wire [10:0]        load_addr,
    input  wire signed [15:0] load_re,
    input  wire signed [15:0] load_im,
    output reg                busy,
    output reg                done,
    input  wire [10:0]        rd_addr,
    output reg  signed [15:0] rd_re,
    output reg  signed [15:0] rd_im
);
    reg signed [15:0] mem_re [0:2047];
    reg signed [15:0] mem_im [0:2047];
    reg signed [15:0] tw_re [0:1023];
    reg signed [15:0] tw_im [0:1023];
    `include "fft_twiddles.vh"

    function [10:0] bitrev11;
        input [10:0] in;
        integer b;
        begin
            bitrev11 = 11'd0;
            for (b = 0; b < 11; b = b + 1)
                bitrev11[b] = in[10 - b];
        end
    endfunction

    reg               inv_l;
    reg        [3:0]  stage;
    reg        [10:0] base;
    reg        [10:0] j;
    reg        [2:0]  phase;
    reg        [10:0] raddr;
    reg signed [15:0] r_re, r_im;
    reg signed [15:0] ar, ai, br, bi, wr, wi;
    reg               we;
    reg        [10:0] waddr;
    reg signed [15:0] wre, wim;

    wire [11:0] span12 = 12'd1 << stage;
    wire [11:0] a12    = {1'b0, base} + {1'b0, j};
    wire [11:0] b12    = a12 + span12;
    wire [10:0] tw_full = j << (4'd10 - stage);

    wire signed [31:0] pr_full = br * wr - bi * wi;
    wire signed [31:0] pi_full = br * wi + bi * wr;
    wire signed [15:0] pr = pr_full >>> 15;
    wire signed [15:0] pi = pi_full >>> 15;
    wire signed [16:0] sum_r = ar + pr;
    wire signed [16:0] sum_i = ai + pi;
    wire signed [16:0] dif_r = ar - pr;
    wire signed [16:0] dif_i = ai - pi;

    wire [10:0] mem_raddr = busy ? raddr : rd_addr;

    always @(posedge clk) begin
        r_re <= mem_re[mem_raddr];
        r_im <= mem_im[mem_raddr];
        rd_re <= r_re;
        rd_im <= inv_l ? -r_im : r_im;
    end

    always @(posedge clk) begin
        if (we) begin
            mem_re[waddr] <= wre;
            mem_im[waddr] <= wim;
        end
    end

    always @(posedge clk) begin
        if (!aresetn) begin
            busy  <= 1'b0;
            done  <= 1'b0;
            we    <= 1'b0;
            phase <= 3'd0;
            stage <= 4'd0;
            base  <= 11'd0;
            j     <= 11'd0;
            inv_l <= 1'b0;
        end else begin
            we <= 1'b0;
            if (!busy) begin
                if (load_we) begin
                    we    <= 1'b1;
                    waddr <= bitrev11(load_addr);
                    wre   <= load_re;
                    wim   <= inverse ? -load_im : load_im;
                end
                if (start) begin
                    busy  <= 1'b1;
                    done  <= 1'b0;
                    inv_l <= inverse;
                    stage <= 4'd0;
                    base  <= 11'd0;
                    j     <= 11'd0;
                    phase <= 3'd0;
                end
            end else begin
                case (phase)
                    3'd0: begin
                        raddr <= a12[10:0];
                        phase <= 3'd1;
                    end
                    3'd1: begin
                        raddr <= b12[10:0];
                        phase <= 3'd2;
                    end
                    3'd2: begin
                        ar    <= r_re;
                        ai    <= r_im;
                        phase <= 3'd3;
                    end
                    3'd3: begin
                        br    <= r_re;
                        bi    <= r_im;
                        wr    <= tw_re[tw_full[9:0]];
                        wi    <= tw_im[tw_full[9:0]];
                        phase <= 3'd4;
                    end
                    3'd4: begin
                        we    <= 1'b1;
                        waddr <= a12[10:0];
                        wre   <= sum_r[16:1];
                        wim   <= sum_i[16:1];
                        phase <= 3'd5;
                    end
                    default: begin
                        we    <= 1'b1;
                        waddr <= b12[10:0];
                        wre   <= dif_r[16:1];
                        wim   <= dif_i[16:1];
                        phase <= 3'd0;
                        if ({1'b0, j} + 12'd1 < span12) begin
                            j <= j + 11'd1;
                        end else begin
                            j <= 11'd0;
                            if ({1'b0, base} + (span12 << 1) < 12'd2048)
                                base <= ({1'b0, base} + (span12 << 1));
                            else if (stage == 4'd10) begin
                                busy <= 1'b0;
                                done <= 1'b1;
                            end else begin
                                stage <= stage + 4'd1;
                                base  <= 11'd0;
                            end
                        end
                    end
                endcase
            end
        end
    end
endmodule
