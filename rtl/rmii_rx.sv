module rmii_rx (
    input  wire       clk,
    input  wire       rstn,
    input  wire       crs_dv,
    input  wire [1:0] rxd,
    output reg  [7:0] m_data,
    output reg        m_valid,
    output reg        frame_done
);
    localparam IDLE = 2'd0, PRE = 2'd1, DATA = 2'd2;

    reg [1:0] state;
    reg [7:0] sr;
    reg [1:0] cnt;
    reg       dv_d;

    always @(posedge clk) begin
        if (!rstn) begin
            state      <= IDLE;
            m_valid    <= 1'b0;
            frame_done <= 1'b0;
            dv_d       <= 1'b0;
            cnt        <= 2'd0;
        end else begin
            m_valid    <= 1'b0;
            frame_done <= 1'b0;
            dv_d       <= crs_dv;

            case (state)
            IDLE: begin
                if (crs_dv && rxd == 2'b01)
                    state <= PRE;
            end

            PRE: begin
                if (!crs_dv && !dv_d)
                    state <= IDLE;
                else if (crs_dv) begin
                    if (rxd == 2'b11) begin
                        state <= DATA;
                        cnt   <= 2'd0;
                    end else if (rxd != 2'b01)
                        state <= IDLE;
                end
            end

            DATA: begin
                if (!crs_dv && !dv_d) begin
                    state      <= IDLE;
                    frame_done <= 1'b1;
                end else if (crs_dv) begin
                    sr  <= {rxd, sr[7:2]};
                    cnt <= cnt + 2'd1;
                    if (cnt == 2'd3) begin
                        m_data  <= {rxd, sr[7:2]};
                        m_valid <= 1'b1;
                    end
                end
            end

            default: state <= IDLE;
            endcase
        end
    end
endmodule
