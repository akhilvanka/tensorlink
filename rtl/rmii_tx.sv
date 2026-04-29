module rmii_tx (
    input  wire       clk,
    input  wire       rstn,
    input  wire       s_valid,
    input  wire [7:0] s_data,
    output reg        s_ready,
    output reg        txen,
    output reg  [1:0] txd
);
    localparam IDLE = 1'd0, SEND = 1'd1;

    reg       state;
    reg [7:0] cur;
    reg [1:0] cnt;
    reg [5:0] ipg;

    always @(posedge clk) begin
        if (!rstn) begin
            state   <= IDLE;
            txen    <= 1'b0;
            txd     <= 2'b00;
            s_ready <= 1'b0;
            ipg     <= 6'd0;
        end else begin
            s_ready <= 1'b0;

            case (state)
            IDLE: begin
                txen <= 1'b0;
                if (ipg != 0)
                    ipg <= ipg - 6'd1;
                else if (s_valid) begin

                    cur     <= s_data;
                    txd     <= s_data[1:0];
                    txen    <= 1'b1;
                    cnt     <= 2'd1;
                    s_ready <= 1'b1;
                    state   <= SEND;
                end
            end

            SEND: begin
                txd <= cur[{cnt, 1'b0} +: 2];
                if (cnt == 2'd3) begin
                    if (s_valid) begin
                        cur     <= s_data;
                        s_ready <= 1'b1;
                        cnt     <= 2'd0;
                    end else begin

                        state <= IDLE;
                        ipg   <= 6'd48;
                    end
                end else
                    cnt <= cnt + 2'd1;
            end
            endcase

            if (state == IDLE && ipg == 6'd48)
                txen <= 1'b0;
        end
    end
endmodule
