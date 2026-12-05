// One-shot packet capture for a single RFDC ADC stream (I or Q).
// The converter is never backpressured: s_axis_tready stays high.
// On a rising edge of arm, BEATS words are forwarded, with tlast on the last.
// arm comes from a slower clock and is synchronized here.
//
// The I and Q captures share one GPIO arm but have their own synchronizers,
// FIFOs and DMAs. Start skew, or beats dropped while m_axis_tready is low,
// can leave I and Q misaligned in the Python buffers.

module axis_capture #(
    parameter integer DATA_BITS = 128,
    parameter integer BEATS     = 4096
) (
    input  wire                     aclk,
    input  wire                     aresetn,
    input  wire                     arm,
    input  wire [DATA_BITS-1:0]     s_axis_tdata,
    input  wire                     s_axis_tvalid,
    output wire                     s_axis_tready,
    output wire [DATA_BITS-1:0]     m_axis_tdata,
    output wire                     m_axis_tvalid,
    output wire                     m_axis_tlast,
    input  wire                     m_axis_tready
);

    assign s_axis_tready = 1'b1;

    (* ASYNC_REG = "TRUE" *) reg [2:0] arm_sync;
    always @(posedge aclk) begin
        if (!aresetn)
            arm_sync <= 3'b000;
        else
            arm_sync <= {arm_sync[1:0], arm};
    end
    wire arm_rise = arm_sync[1] & ~arm_sync[2];

    localparam integer COUNT_BITS = 16;
    reg                      busy;
    reg [COUNT_BITS-1:0]     count;

    wire fire = busy & s_axis_tvalid;
    wire xfer = fire & m_axis_tready;
    wire last = (count == BEATS - 1);

    always @(posedge aclk) begin
        if (!aresetn) begin
            busy  <= 1'b0;
            count <= {COUNT_BITS{1'b0}};
        end else if (!busy) begin
            count <= {COUNT_BITS{1'b0}};
            if (arm_rise)
                busy <= 1'b1;
        end else if (xfer && last) begin
            busy  <= 1'b0;
            count <= {COUNT_BITS{1'b0}};
        end else if (xfer) begin
            count <= count + 1'b1;
        end
    end

    assign m_axis_tdata  = s_axis_tdata;
    assign m_axis_tvalid = fire;
    assign m_axis_tlast  = fire & last;

endmodule
