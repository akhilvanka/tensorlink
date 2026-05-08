module systolic16 (
    input  wire               clk,
    input  wire               rstn,
    input  wire               start,
    input  wire [5:0]         k,
    output reg                busy,
    output reg                done,

    output reg  [5:0]         t,
    input  wire [16*8-1:0]    a_row,
    input  wire [16*8-1:0]    b_col,

    output wire [256*32-1:0]  c_flat
);
    reg [5:0] k_r;
    reg [6:0] cyc;

    reg signed [7:0]  a_pipe [0:15][0:15];
    reg signed [7:0]  b_pipe [0:15][0:15];
    reg signed [31:0] acc    [0:15][0:15];

    genvar gi, gj;
    generate
        for (gi = 0; gi < 16; gi = gi + 1) begin : g_row
            for (gj = 0; gj < 16; gj = gj + 1) begin : g_col
                wire signed [7:0] a_in = (gj == 0) ? $signed(a_row[8*gi +: 8])
                                                   : a_pipe[gi][gj-1];
                wire signed [7:0] b_in = (gi == 0) ? $signed(b_col[8*gj +: 8])
                                                   : b_pipe[gi-1][gj];
                always @(posedge clk) begin
                    if (busy) begin
                        a_pipe[gi][gj] <= a_in;
                        b_pipe[gi][gj] <= b_in;
                        acc[gi][gj]    <= acc[gi][gj] + a_in * b_in;
                    end else if (start) begin

                        a_pipe[gi][gj] <= 8'sd0;
                        b_pipe[gi][gj] <= 8'sd0;
                        acc[gi][gj]    <= 32'sd0;
                    end
                end
                assign c_flat[32*(16*gi+gj) +: 32] = acc[gi][gj];
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (!rstn) begin
            busy <= 1'b0;
            done <= 1'b0;
            t    <= 6'd0;
        end else begin
            done <= 1'b0;
            if (start && !busy) begin
                busy <= 1'b1;
                k_r  <= k;
                t    <= 6'd0;
                cyc  <= 7'd0;
            end else if (busy) begin
                t   <= t + 6'd1;
                cyc <= cyc + 7'd1;
                if (cyc == {1'b0, k_r} + 7'd30) begin
                    busy <= 1'b0;
                    done <= 1'b1;
                end
            end
        end
    end
endmodule
