module eth_rx #(
    parameter [47:0] OUR_MAC = 48'h02_54_4C_4B_A7_01,
    parameter [31:0] OUR_IP  = 32'hC0_A8_01_4D,
    parameter [15:0] PORT    = 16'd5005
) (
    input  wire        clk,
    input  wire        rstn,

    input  wire [7:0]  m_data,
    input  wire        m_valid,
    input  wire        frame_done,

    output reg         pay_valid,
    output reg  [7:0]  pay_data,
    output reg  [10:0] pay_idx,

    output reg         udp_ok,
    output reg         arp_ok,

    output wire        rx_active,

    output reg  [47:0] src_mac,
    output reg  [31:0] src_ip,
    output reg  [15:0] src_port,
    output reg  [10:0] pay_len,

    output reg  [47:0] arp_sha,
    output reg  [31:0] arp_spa
);
    localparam [31:0] CRC_RESIDUE = 32'hDEBB20E3;

    localparam [15:0] ETHERTYPE_ARP  = 16'h0806;
    localparam [15:0] ETHERTYPE_IPV4 = 16'h0800;

    reg [10:0] idx;
    reg [31:0] crc;
    wire [31:0] crc_next;

    crc32_step u_crc (.crc_in(crc), .data(m_data), .crc_out(crc_next));

    reg dst_ok;
    reg bcast;
    reg is_arp, is_ip;
    reg arp_good;
    reg ip_good;
    reg [15:0] ethertype;
    reg [15:0] udp_len;

    wire [10:0] idx_cap = (idx == 11'h7FF) ? idx : idx + 11'd1;

    assign rx_active = (idx != 11'd0);

    integer k;

    always @(posedge clk) begin
        if (!rstn) begin
            idx       <= 11'd0;
            crc       <= 32'hFFFFFFFF;
            pay_valid <= 1'b0;
            udp_ok    <= 1'b0;
            arp_ok    <= 1'b0;
            dst_ok    <= 1'b1;
            bcast     <= 1'b1;
            is_arp    <= 1'b0;
            is_ip     <= 1'b0;
            arp_good  <= 1'b1;
            ip_good   <= 1'b1;
        end else begin
            pay_valid <= 1'b0;
            udp_ok    <= 1'b0;
            arp_ok    <= 1'b0;

            if (m_valid) begin
                crc <= crc_next;
                idx <= idx_cap;

                if (idx <= 11'd5) begin
                    if (m_data != OUR_MAC[8*(5-idx[2:0]) +: 8]) dst_ok <= 1'b0;
                    if (m_data != 8'hFF)                        bcast  <= 1'b0;
                end
                if (idx >= 11'd6 && idx <= 11'd11)
                    src_mac[8*(11-idx[3:0]) +: 8] <= m_data;

                if (idx == 11'd12) ethertype[15:8] <= m_data;
                if (idx == 11'd13) begin
                    ethertype[7:0] <= m_data;
                    is_arp <= ({ethertype[15:8], m_data} == ETHERTYPE_ARP);
                    is_ip  <= ({ethertype[15:8], m_data} == ETHERTYPE_IPV4);
                end

                if (idx == 11'd14 && m_data != 8'h00) arp_good <= 1'b0;
                if (idx == 11'd15 && m_data != 8'h01) arp_good <= 1'b0;
                if (idx == 11'd16 && m_data != 8'h08) arp_good <= 1'b0;
                if (idx == 11'd17 && m_data != 8'h00) arp_good <= 1'b0;
                if (idx == 11'd18 && m_data != 8'h06) arp_good <= 1'b0;
                if (idx == 11'd19 && m_data != 8'h04) arp_good <= 1'b0;
                if (idx == 11'd20 && m_data != 8'h00) arp_good <= 1'b0;
                if (idx == 11'd21 && m_data != 8'h01) arp_good <= 1'b0;
                if (idx >= 11'd22 && idx <= 11'd27)
                    arp_sha[8*(27-idx[4:0]) +: 8] <= m_data;
                if (idx >= 11'd28 && idx <= 11'd31)
                    arp_spa[8*(31-idx[4:0]) +: 8] <= m_data;
                if (idx >= 11'd38 && idx <= 11'd41) begin
                    if (m_data != OUR_IP[8*(41-idx[5:0]) +: 8]) arp_good <= 1'b0;
                end

                if (idx == 11'd14 && m_data != 8'h45) ip_good <= 1'b0;
                if (idx == 11'd20 && (m_data & 8'h3F) != 8'h00) ip_good <= 1'b0;
                if (idx == 11'd21 && m_data != 8'h00) ip_good <= 1'b0;
                if (idx == 11'd23 && m_data != 8'd17) ip_good <= 1'b0;
                if (idx >= 11'd26 && idx <= 11'd29)
                    src_ip[8*(29-idx[4:0]) +: 8] <= m_data;
                if (idx >= 11'd30 && idx <= 11'd33) begin
                    if (m_data != OUR_IP[8*(33-idx[5:0]) +: 8]) ip_good <= 1'b0;
                end
                if (idx == 11'd34) src_port[15:8] <= m_data;
                if (idx == 11'd35) src_port[7:0]  <= m_data;
                if (idx == 11'd36 && m_data != PORT[15:8]) ip_good <= 1'b0;
                if (idx == 11'd37 && m_data != PORT[7:0])  ip_good <= 1'b0;
                if (idx == 11'd38) udp_len[15:8] <= m_data;
                if (idx == 11'd39) begin
                    udp_len[7:0] <= m_data;
                    pay_len <= {udp_len[10:8], m_data} - 11'd8;
                end

                if (idx >= 11'd42 && (idx - 11'd42) < pay_len) begin
                    pay_valid <= 1'b1;
                    pay_data  <= m_data;
                    pay_idx   <= idx - 11'd42;
                end
            end

            if (frame_done) begin
                if (crc == CRC_RESIDUE && idx >= 11'd64 && (dst_ok || bcast)) begin
                    if (is_arp && arp_good)               arp_ok <= 1'b1;
                    if (is_ip  && ip_good && pay_len > 0) udp_ok <= 1'b1;
                end

                idx      <= 11'd0;
                crc      <= 32'hFFFFFFFF;
                dst_ok   <= 1'b1;
                bcast    <= 1'b1;
                is_arp   <= 1'b0;
                is_ip    <= 1'b0;
                arp_good <= 1'b1;
                ip_good  <= 1'b1;
            end
        end
    end
endmodule
