module rvc(input logic [15:0] c, output logic [31:0] insn);
    wire [4:0] rd = c[11:7];
    wire [4:0] rs2 = c[6:2];
    wire [4:0] r1 = {2'b01,c[9:7]};
    wire [4:0] r2 = {2'b01,c[4:2]};
    wire [11:0] ci = {{7{c[12]}},c[6:2]};
    wire [11:0] lw = {5'b0,c[5],c[12:10],c[6],2'b0};
    wire [11:0] ld = {4'b0,c[6:5],c[12:10],3'b0};
    wire [11:0] jump = {c[12],c[8],c[10:9],c[6],c[7],c[2],c[11],c[5:3],1'b0};
    wire [8:0] branch = {c[12],c[6:5],c[2],c[11:10],c[4:3],1'b0};
    wire [11:0] add4sp = {2'b0,c[10:7],c[12:11],c[5],c[6],2'b0};
    function automatic [31:0] i(input [11:0] imm, input [4:0] rs1,
                                 input [2:0] f, input [4:0] dest, input [6:0] op);
        i = {imm,rs1,f,dest,op};
    endfunction
    function automatic [31:0] s(input [11:0] imm, input [4:0] base,
                                 input [2:0] f, input [4:0] value);
        s = {imm[11:5],value,base,f,imm[4:0],7'h23};
    endfunction
    always_comb begin
        insn = 0;
        case ({c[15:13],c[1:0]})
            5'b00000: if (add4sp != 0) insn = i(add4sp,2,0,r2,7'h13);
            5'b01000: insn = i(lw,r1,2,r2,7'h03);
            5'b01100: insn = i(ld,r1,3,r2,7'h03);
            5'b11000: insn = s(lw,r1,2,r2);
            5'b11100: insn = s(ld,r1,3,r2);
            5'b00001: insn = i(ci,rd,0,rd,7'h13);
            5'b00101: if (rd != 0) insn = i(ci,rd,0,rd,7'h1b);
            5'b01001: insn = i(ci,0,0,rd,7'h13);
            5'b01101: if (ci != 0) begin
                if (rd == 2) insn = i({{3{c[12]}},c[4:3],c[5],c[2],c[6],4'b0},2,0,2,7'h13);
                else insn = {{15{c[12]}},c[6:2],rd,7'h37};
            end
            5'b10001: case (c[11:10])
                0,1: insn = i({1'b0,c[10],4'b0,c[12],rs2},r1,5,r1,7'h13);
                2: insn = i(ci,r1,7,r1,7'h13);
                3: case ({c[12],c[6:5]})
                    0: insn = {7'h20,r2,r1,3'd0,r1,7'h33};
                    1: insn = {7'h00,r2,r1,3'd4,r1,7'h33};
                    2: insn = {7'h00,r2,r1,3'd6,r1,7'h33};
                    3: insn = {7'h00,r2,r1,3'd7,r1,7'h33};
                    4: insn = {7'h20,r2,r1,3'd0,r1,7'h3b};
                    5: insn = {7'h00,r2,r1,3'd0,r1,7'h3b};
                    default: insn = 0;
                endcase
            endcase
            5'b10101: insn = {jump[11],jump[10:1],jump[11],{8{jump[11]}},5'b0,7'h6f};
            5'b11001,5'b11101:
                insn = {{4{branch[8]}},branch[7:5],5'b0,r1,2'b0,c[13],branch[4:1],branch[8],7'h63};
            5'b00010: insn = i({6'b0,c[12],rs2},rd,1,rd,7'h13);
            5'b01010: if (rd != 0) insn = i({4'b0,c[3:2],c[12],c[6:4],2'b0},2,2,rd,7'h03);
            5'b01110: if (rd != 0) insn = i({3'b0,c[4:2],c[12],c[6:5],3'b0},2,3,rd,7'h03);
            5'b10010: if (rs2 == 0) begin
                if (rd != 0) insn = i(0,rd,0,{4'b0,c[12]},7'h67);
                else if (c[12]) insn = 32'h00100073;
            end else insn = {7'b0,rs2,(c[12] ? rd : 5'd0),3'b0,rd,7'h33};
            5'b11010: insn = s({4'b0,c[8:7],c[12:9],2'b0},2,2,rs2);
            5'b11110: insn = s({3'b0,c[9:7],c[12:10],3'b0},2,3,rs2);
            default: insn = 0;
        endcase
    end
endmodule
