// Combinational copy of one ADC stream to the capture path and the sensing engine.
// Both sinks keep tready high, so the converter is not backpressured.

module axis_tap (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXIS:M0_AXIS:M1_AXIS, FREQ_HZ 240000000" *)
    input  wire         aclk,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS TDATA" *)
    input  wire [127:0] s_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS TVALID" *)
    input  wire         s_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 S_AXIS TREADY" *)
    output wire         s_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M0_AXIS TDATA" *)
    output wire [127:0] m0_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M0_AXIS TVALID" *)
    output wire         m0_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M0_AXIS TREADY" *)
    input  wire         m0_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M1_AXIS TDATA" *)
    output wire [127:0] m1_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M1_AXIS TVALID" *)
    output wire         m1_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 M1_AXIS TREADY" *)
    input  wire         m1_axis_tready
);
    wire unused_ready = m0_axis_tready & m1_axis_tready & aclk;
    // Never stop the converter. A low tready on the DMA side must not
    // hide samples from the sensing engine.
    assign s_axis_tready  = 1'b1 | unused_ready & 1'b0;
    assign m0_axis_tvalid = s_axis_tvalid;
    assign m1_axis_tvalid = s_axis_tvalid;
    assign m0_axis_tdata  = s_axis_tdata;
    assign m1_axis_tdata  = s_axis_tdata;
endmodule
