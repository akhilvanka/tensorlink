// the Verilator harness drives this module directly.
module tensorlink_top #(
    parameter [47:0] OUR_MAC = 48'h02_54_4C_4B_A7_01,
    parameter [31:0] OUR_IP  = 32'hC0_A8_01_4D,
    parameter [15:0] PORT    = 16'd5005
) (
    input  wire        clk50,
    input  wire        rstn,

    input  wire        rmii_crs_dv,
    input  wire [1:0]  rmii_rxd,
    output wire        rmii_txen,
    output wire [1:0]  rmii_txd,

    output wire [31:0] jobs_done,
    output wire        busy
);

    wire [7:0]  rx_data;
    wire        rx_valid, rx_done;

    rmii_rx u_rmii_rx (
        .clk(clk50), .rstn(rstn),
        .crs_dv(rmii_crs_dv), .rxd(rmii_rxd),
        .m_data(rx_data), .m_valid(rx_valid), .frame_done(rx_done)
    );

    wire        pay_valid;
    wire [7:0]  pay_data;
    wire [10:0] pay_idx, pay_len;
    wire        udp_ok, arp_ok, rx_active;
    wire [47:0] src_mac, arp_sha;
    wire [31:0] src_ip, arp_spa;
    wire [15:0] src_port;

    eth_rx #(.OUR_MAC(OUR_MAC), .OUR_IP(OUR_IP), .PORT(PORT)) u_eth_rx (
        .clk(clk50), .rstn(rstn),
        .m_data(rx_data), .m_valid(rx_valid), .frame_done(rx_done),
        .pay_valid(pay_valid), .pay_data(pay_data), .pay_idx(pay_idx),
        .udp_ok(udp_ok), .arp_ok(arp_ok), .rx_active(rx_active),
        .src_mac(src_mac), .src_ip(src_ip), .src_port(src_port),
        .pay_len(pay_len),
        .arp_sha(arp_sha), .arp_spa(arp_spa)
    );

    reg        arp_pend;
    reg [47:0] arp_mac;
    reg [31:0] arp_ip;
    wire       arp_busy;

    always @(posedge clk50) begin
        if (!rstn)
            arp_pend <= 1'b0;
        else begin
            if (arp_ok) begin
                arp_pend <= 1'b1;
                arp_mac  <= arp_sha;
                arp_ip   <= arp_spa;
            end else if (arp_busy)
                arp_pend <= 1'b0;
        end
    end

    wire        udp_req, udp_busy;
    wire [10:0] udp_len, pl_addr;
    wire [47:0] eng_mac;
    wire [31:0] eng_ip;
    wire [15:0] eng_port;
    wire [7:0]  pl_data;

    gemm_engine u_engine (
        .clk(clk50), .rstn(rstn),
        .pay_valid(pay_valid), .pay_data(pay_data), .pay_idx(pay_idx),
        .udp_ok(udp_ok), .rx_active(rx_active),
        .src_mac(src_mac), .src_ip(src_ip), .src_port(src_port),
        .pay_len(pay_len),
        .udp_req(udp_req), .udp_len(udp_len), .udp_busy(udp_busy),
        .dst_mac(eng_mac), .dst_ip(eng_ip), .dst_port(eng_port),
        .pl_addr(pl_addr), .pl_data(pl_data),
        .jobs_done(jobs_done), .busy(busy)
    );

    wire       tx_valid, tx_ready;
    wire [7:0] tx_data;

    eth_tx #(.OUR_MAC(OUR_MAC), .OUR_IP(OUR_IP), .PORT(PORT)) u_eth_tx (
        .clk(clk50), .rstn(rstn),
        .arp_req(arp_pend), .arp_busy(arp_busy),
        .udp_req(udp_req), .udp_len(udp_len), .udp_busy(udp_busy),
        .tgt_mac(arp_pend ? arp_mac : eng_mac),
        .tgt_ip (arp_pend ? arp_ip  : eng_ip),
        .tgt_port(eng_port),
        .pl_addr(pl_addr), .pl_data(pl_data),
        .s_valid(tx_valid), .s_data(tx_data), .s_ready(tx_ready)
    );

    rmii_tx u_rmii_tx (
        .clk(clk50), .rstn(rstn),
        .s_valid(tx_valid), .s_data(tx_data), .s_ready(tx_ready),
        .txen(rmii_txen), .txd(rmii_txd)
    );
endmodule
