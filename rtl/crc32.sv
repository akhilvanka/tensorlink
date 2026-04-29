module crc32_step (
    input  wire [31:0] crc_in,
    input  wire [7:0]  data,
    output wire [31:0] crc_out
);
    function automatic [31:0] step(input [31:0] c, input [7:0] d);
        reg [31:0] x;
        integer i;
        begin
            x = c ^ {24'h0, d};
            for (i = 0; i < 8; i = i + 1)
                x = (x >> 1) ^ (x[0] ? 32'hEDB88320 : 32'h0);
            step = x;
        end
    endfunction

    assign crc_out = step(crc_in, data);
endmodule
