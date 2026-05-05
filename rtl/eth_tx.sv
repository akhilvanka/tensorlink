module eth_tx #(
    parameter [47:0] OUR_MAC = 48'h02_54_4C_4B_A7_01,
    parameter [31:0] OUR_IP  = 32'hC0_A8_01_4D,
    parameter [15:0] PORT    = 16'd5005
) (
    input  wire        clk,
    input  wire        rstn,

    input  wire        arp_req,
    output reg         arp_busy,

    input  wire        udp_req,
    input  wire [10:0] udp_len,
    output reg         udp_busy,

    input  wire [47:0] tgt_mac,
    input  wire [31:0] tgt_ip,
    input  wire [15:0] tgt_port,

    output reg  [10:0] pl_addr,
    input  wire [7:0]  pl_data,

    output reg         s_valid,
    output reg  [7:0]  s_data,
    input  wire        s_ready
);
    localparam IDLE  = 3'd0,
               CSUM  = 3'd1,
               LOAD  = 3'd2,
               RUN   = 3'd3,
               FCS   = 3'd4;

    reg [2:0]  state;
    reg        is_arp;
    reg [47:0] dmac;
    reg [31:0] dip;
    reg [15:0] dport;
    reg [10:0] plen;
    reg [10:0] flen;
    reg [15:0] ip_totlen;
    reg [15:0] udp_totlen;

    reg [3:0]  cw;
    reg [19:0] csum;
    reg [15:0] ip_csum;
    reg [15:0] word;
    always @(*) begin
        case (cw)
        4'd0:    word = 16'h4500;
        4'd1:    word = ip_totlen;
        4'd2:    word = 16'h0000;
        4'd3:    word = 16'h4000;
        4'd4:    word = 16'h4011;
        4'd5:    word = OUR_IP[31:16];
        4'd6:    word = OUR_IP[15:0];
        4'd7:    word = dip[31:16];
        default: word = dip[15:0];
        endcase
    end

    reg  [31:0] crc;
    wire [31:0] crc_next;
    crc32_step u_crc (.crc_in(crc), .data(byte_mux), .crc_out(crc_next));

    reg [10:0] bidx;
    reg [3:0]  pidx;
    reg [1:0]  fidx;

    reg [7:0] byte_mux;
    always @(*) begin
        byte_mux = 8'h00;
        if (bidx <= 11'd5)
            byte_mux = dmac[8*(5-bidx[2:0]) +: 8];
        else if (bidx <= 11'd11)
            byte_mux = OUR_MAC[8*(11-bidx[3:0]) +: 8];
        else if (is_arp) begin
            case (bidx)
            11'd12: byte_mux = 8'h08;
            11'd13: byte_mux = 8'h06;
            11'd14: byte_mux = 8'h00;
            11'd15: byte_mux = 8'h01;
            11'd16: byte_mux = 8'h08;
            11'd17: byte_mux = 8'h00;
            11'd18: byte_mux = 8'h06;
            11'd19: byte_mux = 8'h04;
            11'd20: byte_mux = 8'h00;
            11'd21: byte_mux = 8'h02;
            default: begin
                if (bidx <= 11'd27)
                    byte_mux = OUR_MAC[8*(27-bidx[4:0]) +: 8];
                else if (bidx <= 11'd31)
                    byte_mux = OUR_IP[8*(31-bidx[4:0]) +: 8];
                else if (bidx <= 11'd37)
                    byte_mux = dmac[8*(37-bidx[5:0]) +: 8];
                else if (bidx <= 11'd41)
                    byte_mux = dip[8*(41-bidx[5:0]) +: 8];
            end
            endcase
        end else begin
            case (bidx)
            11'd12: byte_mux = 8'h08;
            11'd13: byte_mux = 8'h00;
            11'd14: byte_mux = 8'h45;
            11'd15: byte_mux = 8'h00;
            11'd16: byte_mux = ip_totlen[15:8];
            11'd17: byte_mux = ip_totlen[7:0];
            11'd18: byte_mux = 8'h00;
            11'd19: byte_mux = 8'h00;
            11'd20: byte_mux = 8'h40;
            11'd21: byte_mux = 8'h00;
            11'd22: byte_mux = 8'h40;
            11'd23: byte_mux = 8'd17;
            11'd24: byte_mux = ip_csum[15:8];
            11'd25: byte_mux = ip_csum[7:0];
            11'd26: byte_mux = OUR_IP[31:24];
            11'd27: byte_mux = OUR_IP[23:16];
            11'd28: byte_mux = OUR_IP[15:8];
            11'd29: byte_mux = OUR_IP[7:0];
            11'd30: byte_mux = dip[31:24];
            11'd31: byte_mux = dip[23:16];
            11'd32: byte_mux = dip[15:8];
            11'd33: byte_mux = dip[7:0];
            11'd34: byte_mux = PORT[15:8];
            11'd35: byte_mux = PORT[7:0];
            11'd36: byte_mux = dport[15:8];
            11'd37: byte_mux = dport[7:0];
            11'd38: byte_mux = udp_totlen[15:8];
            11'd39: byte_mux = udp_totlen[7:0];
            11'd40: byte_mux = 8'h00;
            11'd41: byte_mux = 8'h00;
            default:
                if (bidx - 11'd42 < plen)
                    byte_mux = pl_data;
            endcase
        end
    end

    wire [31:0] fcs = ~crc;

    always @(posedge clk) begin
        if (!rstn) begin
            state    <= IDLE;
            s_valid  <= 1'b0;
            arp_busy <= 1'b0;
            udp_busy <= 1'b0;
            pl_addr  <= 11'd0;
        end else begin
            case (state)
            IDLE: begin
                s_valid <= 1'b0;
                if (arp_req) begin
                    is_arp   <= 1'b1;
                    arp_busy <= 1'b1;
                    dmac     <= tgt_mac;
                    dip      <= tgt_ip;
                    flen     <= 11'd60;
                    pidx     <= 4'd0;
                    state    <= LOAD;
                end else if (udp_req) begin
                    is_arp     <= 1'b0;
                    udp_busy   <= 1'b1;
                    dmac       <= tgt_mac;
                    dip        <= tgt_ip;
                    dport      <= tgt_port;
                    plen       <= udp_len;
                    flen       <= (11'd42 + udp_len < 11'd60) ? 11'd60
                                                              : 11'd42 + udp_len;
                    ip_totlen  <= 16'd28 + {5'd0, udp_len};
                    udp_totlen <= 16'd8  + {5'd0, udp_len};
                    cw         <= 4'd0;
                    csum       <= 20'd0;
                    pidx       <= 4'd0;
                    state      <= CSUM;
                end
            end

            CSUM: begin
                csum <= csum + {4'd0, word};
                if (cw == 4'd8) begin
                    state <= LOAD;
                end else
                    cw <= cw + 4'd1;
            end

            LOAD: begin

                ip_csum <= ~(csum[15:0] + {12'd0, csum[19:16]});
                crc     <= 32'hFFFFFFFF;
                bidx    <= 11'd0;
                pl_addr <= 11'd0;
                s_valid <= 1'b1;
                s_data  <= 8'h55;
                pidx    <= 4'd0;
                fidx    <= 2'd0;
                state   <= RUN;
            end

            RUN: begin
                if (s_ready) begin
                    if (pidx < 4'd7) begin

                        pidx   <= pidx + 4'd1;
                        s_data <= (pidx == 4'd6) ? 8'hD5 : 8'h55;
                    end else if (pidx == 4'd7) begin

                        pidx   <= 4'd8;
                        s_data <= byte_mux;
                        crc    <= crc_next;
                        bidx   <= bidx + 11'd1;
                    end else if (bidx < flen) begin
                        s_data  <= byte_mux;
                        crc     <= crc_next;
                        bidx    <= bidx + 11'd1;

                        pl_addr <= bidx - 11'd41;
                    end else begin
                        s_data <= fcs[7:0];
                        fidx   <= 2'd1;
                        state  <= FCS;
                    end
                end
            end

            FCS: begin
                if (s_ready) begin
                    if (fidx == 2'd0) begin
                        s_valid  <= 1'b0;
                        arp_busy <= 1'b0;
                        udp_busy <= 1'b0;
                        state    <= IDLE;
                    end else begin
                        s_data <= fcs[8*fidx +: 8];
                        fidx   <= fidx + 2'd1;
                    end
                end
            end

            default: state <= IDLE;
            endcase
        end
    end
endmodule
