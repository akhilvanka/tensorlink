// counter on the LEDs and seven-segment display. The Verilator harness

module nexys_a7_top (
    input  wire        CLK100MHZ,
    input  wire        CPU_RESETN,

    output wire        ETH_REFCLK,
    output wire        ETH_RSTN,
    input  wire        ETH_CRSDV,
    input  wire [1:0]  ETH_RXD,
    output wire        ETH_TXEN,
    output wire [1:0]  ETH_TXD,
    output wire        ETH_MDC,

    output wire [15:0] LED,
    output wire [7:0]  AN,
    output wire [6:0]  SEG
);

    wire clk_fb, clk50_raw, clk50, locked;

    MMCME2_BASE #(
        .CLKIN1_PERIOD   (10.0),
        .CLKFBOUT_MULT_F (10.0),
        .DIVCLK_DIVIDE   (1),
        .CLKOUT0_DIVIDE_F(20.0)
    ) u_mmcm (
        .CLKIN1  (CLK100MHZ),
        .CLKFBIN (clk_fb),
        .CLKFBOUT(clk_fb),
        .CLKOUT0 (clk50_raw),
        .LOCKED  (locked),
        .RST     (1'b0),
        .PWRDWN  (1'b0),
        .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .CLKFBOUTB()
    );

    BUFG u_bufg (.I(clk50_raw), .O(clk50));

    ODDR #(
        .DDR_CLK_EDGE("OPPOSITE_EDGE"),
        .INIT(1'b0), .SRTYPE("SYNC")
    ) u_refclk (
        .Q(ETH_REFCLK), .C(clk50),
        .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0)
    );

    reg [18:0] por = 19'd0;
    wire por_done = por[18];
    always @(posedge clk50) begin
        if (!locked)
            por <= 19'd0;
        else if (!por_done)
            por <= por + 19'd1;
    end
    assign ETH_RSTN = por_done;
    assign ETH_MDC  = 1'b0;

    reg [1:0] rst_sync = 2'b00;
    always @(posedge clk50)
        rst_sync <= {rst_sync[0], CPU_RESETN & locked & por_done};
    wire rstn = rst_sync[1];

    reg       crs_dv_q;
    reg [1:0] rxd_q;
    always @(posedge clk50) begin
        crs_dv_q <= ETH_CRSDV;
        rxd_q    <= ETH_RXD;
    end

    wire [31:0] jobs_done;
    wire        busy;

    tensorlink_top u_core (
        .clk50      (clk50),
        .rstn       (rstn),
        .rmii_crs_dv(crs_dv_q),
        .rmii_rxd   (rxd_q),
        .rmii_txen  (ETH_TXEN),
        .rmii_txd   (ETH_TXD),
        .jobs_done  (jobs_done),
        .busy       (busy)
    );

    assign LED = {busy, ETH_TXEN, crs_dv_q, por_done, jobs_done[11:0]};

    seg7 u_seg7 (
        .clk  (clk50),
        .value(jobs_done),
        .an   (AN),
        .seg  (SEG)
    );
endmodule
