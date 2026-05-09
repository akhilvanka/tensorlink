module gemm_engine #(
    parameter [31:0] CLK_HZ = 32'd50_000_000
) (
    input  wire        clk,
    input  wire        rstn,

    input  wire        pay_valid,
    input  wire [7:0]  pay_data,
    input  wire [10:0] pay_idx,
    input  wire        udp_ok,
    input  wire        rx_active,
    input  wire [47:0] src_mac,
    input  wire [31:0] src_ip,
    input  wire [15:0] src_port,
    input  wire [10:0] pay_len,

    output reg         udp_req,
    output reg  [10:0] udp_len,
    input  wire        udp_busy,
    output reg  [47:0] dst_mac,
    output reg  [31:0] dst_ip,
    output reg  [15:0] dst_port,
    input  wire [10:0] pl_addr,
    output reg  [7:0]  pl_data,

    output reg  [31:0] jobs_done,
    output wire        busy
);
    localparam [31:0] MAGIC_REQ  = 32'h544C4B51;
    localparam [31:0] MAGIC_PING = 32'h544C4B50;

    reg [31:0] magic, seq;
    reg [15:0] kf;
    reg [3:0]  arow;
    reg [4:0]  acol;
    reg [8:0]  bcnt;

    reg [7:0] a_ram [0:15][0:31];
    reg [7:0] b_ram [0:15][0:31];

    wire [5:0] km1 = kf[5:0] - 6'd1;
    reg b_phase;

    always @(posedge clk) begin
        if (pay_valid) begin
            case (pay_idx)
            11'd0:  magic[31:24] <= pay_data;
            11'd1:  magic[23:16] <= pay_data;
            11'd2:  magic[15:8]  <= pay_data;
            11'd3:  magic[7:0]   <= pay_data;
            11'd4:  seq[31:24]   <= pay_data;
            11'd5:  seq[23:16]   <= pay_data;
            11'd6:  seq[15:8]    <= pay_data;
            11'd7:  seq[7:0]     <= pay_data;
            11'd10: kf[15:8]     <= pay_data;
            11'd11: kf[7:0]      <= pay_data;
            default: ;
            endcase

            if (pay_idx == 11'd0) begin
                arow    <= 4'd0;
                acol    <= 5'd0;
                bcnt    <= 9'd0;
                b_phase <= 1'b0;
            end else if (pay_idx >= 11'd12) begin
                if (!b_phase) begin

                    a_ram[arow][acol] <= pay_data;
                    if (acol == km1[4:0]) begin
                        acol <= 5'd0;
                        arow <= arow + 4'd1;
                        if (arow == 4'd15) b_phase <= 1'b1;
                    end else
                        acol <= acol + 5'd1;
                end else begin

                    b_ram[bcnt[3:0]][bcnt[8:4]] <= pay_data;
                    bcnt <= bcnt + 9'd1;
                end
            end
        end
    end

    wire k_legal    = (kf >= 16'd1) && (kf <= 16'd32);
    wire gemm_valid = (magic == MAGIC_REQ) && k_legal &&
                      (pay_len == 11'd12 + {kf[5:0], 5'b0});
    wire info_valid = (magic == MAGIC_PING) && (pay_len >= 11'd8);

    reg        pending;
    reg        p_info;
    reg [31:0] p_seq;
    reg [5:0]  p_k;
    reg [47:0] p_mac;
    reg [31:0] p_ip;
    reg [15:0] p_port;

    always @(posedge clk) begin
        if (!rstn)
            pending <= 1'b0;
        else begin

            if (pay_valid && pay_idx == 11'd0)
                pending <= 1'b0;
            if (udp_ok && (gemm_valid || info_valid)) begin
                pending <= 1'b1;
                p_info  <= !gemm_valid;
                p_seq   <= seq;
                p_k     <= kf[5:0];
                p_mac   <= src_mac;
                p_ip    <= src_ip;
                p_port  <= src_port;
            end
            if (take_pending)
                pending <= 1'b0;
        end
    end

    reg         sa_start;
    wire        sa_busy, sa_done;
    wire [5:0]  sa_t;
    wire [16*8-1:0]   a_bus, b_bus;
    wire [256*32-1:0] c_flat;
    reg  [5:0]  j_k;
    reg  [31:0] j_seq;
    reg         j_info;

    genvar gi;
    generate
        for (gi = 0; gi < 16; gi = gi + 1) begin : g_feed
            wire [5:0] ai = sa_t - gi[5:0];
            wire       a_live = (sa_t >= gi[5:0]) && (ai < j_k);
            assign a_bus[8*gi +: 8] = a_live ? a_ram[gi][ai[4:0]] : 8'd0;
            assign b_bus[8*gi +: 8] = a_live ? b_ram[gi][ai[4:0]] : 8'd0;
        end
    endgenerate

    systolic16 u_sa (
        .clk(clk), .rstn(rstn),
        .start(sa_start), .k(j_k),
        .busy(sa_busy), .done(sa_done),
        .t(sa_t), .a_row(a_bus), .b_col(b_bus),
        .c_flat(c_flat)
    );

    localparam IDLE = 2'd0, RUN = 2'd1, SEND = 2'd2;
    reg [1:0] state;

    wire take_pending = (state == IDLE) && pending && !udp_busy &&
                        !udp_req && !rx_active;

    always @(posedge clk) begin
        if (!rstn) begin
            state     <= IDLE;
            sa_start  <= 1'b0;
            udp_req   <= 1'b0;
            jobs_done <= 32'd0;
        end else begin
            sa_start <= 1'b0;

            case (state)
            IDLE: if (take_pending) begin
                j_seq    <= p_seq;
                j_k      <= p_k;
                j_info   <= p_info;
                dst_mac  <= p_mac;
                dst_ip   <= p_ip;
                dst_port <= p_port;
                if (p_info) begin
                    udp_len <= 11'd20;
                    udp_req <= 1'b1;
                    state   <= SEND;
                end else begin
                    sa_start <= 1'b1;
                    state    <= RUN;
                end
            end

            RUN: if (sa_done) begin
                udp_len <= 11'd1036;
                udp_req <= 1'b1;
                state   <= SEND;
            end

            SEND: if (udp_busy) begin
                udp_req <= 1'b0;
                if (!j_info) jobs_done <= jobs_done + 32'd1;
                state <= IDLE;
            end

            default: state <= IDLE;
            endcase
        end
    end

    assign busy = (state != IDLE) || udp_busy;

    wire [9:0] cn = pl_addr[9:0] - 10'd12;
    wire [31:0] c_word = c_flat[{cn[9:2], 5'b0} +: 32];

    always @(posedge clk) begin
        if (j_info) begin
            case (pl_addr[4:0])
            5'd0:  pl_data <= 8'h54;
            5'd1:  pl_data <= 8'h4C;
            5'd2:  pl_data <= 8'h4B;
            5'd3:  pl_data <= 8'h49;
            5'd4:  pl_data <= j_seq[31:24];
            5'd5:  pl_data <= j_seq[23:16];
            5'd6:  pl_data <= j_seq[15:8];
            5'd7:  pl_data <= j_seq[7:0];
            5'd8:  pl_data <= 8'd0;
            5'd9:  pl_data <= 8'd16;
            5'd10: pl_data <= 8'd0;
            5'd11: pl_data <= 8'd32;
            5'd12: pl_data <= CLK_HZ[31:24];
            5'd13: pl_data <= CLK_HZ[23:16];
            5'd14: pl_data <= CLK_HZ[15:8];
            5'd15: pl_data <= CLK_HZ[7:0];
            5'd16: pl_data <= jobs_done[31:24];
            5'd17: pl_data <= jobs_done[23:16];
            5'd18: pl_data <= jobs_done[15:8];
            default: pl_data <= jobs_done[7:0];
            endcase
        end else begin
            case (pl_addr)
            11'd0:  pl_data <= 8'h54;
            11'd1:  pl_data <= 8'h4C;
            11'd2:  pl_data <= 8'h4B;
            11'd3:  pl_data <= 8'h52;
            11'd4:  pl_data <= j_seq[31:24];
            11'd5:  pl_data <= j_seq[23:16];
            11'd6:  pl_data <= j_seq[15:8];
            11'd7:  pl_data <= j_seq[7:0];
            11'd8:  pl_data <= 8'd0;
            11'd9:  pl_data <= 8'd0;
            11'd10: pl_data <= 8'd0;
            11'd11: pl_data <= {2'd0, j_k};
            default: pl_data <= c_word[8*(2'd3 - cn[1:0]) +: 8];
            endcase
        end
    end
endmodule
