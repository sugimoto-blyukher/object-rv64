module pmp (
    input logic [63:0] cfg,
    input logic [239:0] entries,
    input logic [63:0] address,
    input logic [2:0] size,
    input logic [1:0] privilege,
    input logic read_access, write_access, execute_access,
    output logic allowed
);
    logic [32:0] first_byte, last_byte, lower, upper;
    logic [30:0] encoded, mask;
    logic [7:0] attr;
    logic matched;
    always_comb begin
        first_byte = {1'b0,address[31:0]};
        last_byte = first_byte + (33'd1 << size) - 1'b1;
        allowed = privilege == 3;
        matched = 0;
        lower = 0;
        upper = 0;
        encoded = 0;
        mask = 0;
        attr = 0;
        for (integer index=0;index<8;index=index+1) begin
            attr = cfg[index*8 +:8];
            encoded = {1'b0,entries[index*30 +:30]};
            case (attr[4:3])
                1: begin
                    lower = index == 0 ? 33'b0 : {1'b0,entries[(index-1)*30 +:30],2'b0};
                    upper = {encoded,2'b0};
                end
                2: begin
                    lower = {encoded,2'b0};
                    upper = lower + 4;
                end
                3: begin
                    mask = encoded ^ (encoded + 1'b1);
                    lower = {(encoded & ~mask),2'b0};
                    upper = mask[30] ? 33'h100000000 : {(encoded | mask),2'b0} + 4;
                end
                default: begin lower = 0; upper = 0; end
            endcase
            if (!matched && lower < upper && first_byte < upper && last_byte >= lower) begin
                matched = 1;
                allowed = first_byte >= lower && last_byte < upper &&
                          ((privilege == 3 && !attr[7]) ||
                           ((!read_access || attr[0]) && (!write_access || attr[1]) &&
                            (!execute_access || attr[2])));
            end
        end
        if (address[63:32] != 0 || last_byte[32]) allowed = 0;
    end
endmodule
