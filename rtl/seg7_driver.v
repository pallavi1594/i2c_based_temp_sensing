`timescale 1ns / 1ps
//============================================================================
// seg7_driver.v
// Time-multiplexed driver for the Nexys-4's eight common-anode digits.
// Segments (CA..CG, DP) and anodes (AN) are ACTIVE LOW on this board.
//
// Each digit gets a 4-bit code:
//   0-9 digit | 10 blank | 11 '-' | 12 'C' | 13 degree sign | 14 'E' | 15 'r'
// digits = {d7, d6, ..., d0}, d7 is the left-most digit.
//============================================================================
module seg7_driver #(
    parameter integer REFRESH_BITS = 20     // 100MHz / 2^17 per digit ~ 763 Hz
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [31:0] digits,
    input  wire [7:0]  dp_mask,              // 1 = light that digit's dot
    output reg  [6:0]  seg,                  // seg[0]=CA ... seg[6]=CG
    output reg         dp,
    output reg  [7:0]  an
);
    reg [REFRESH_BITS-1:0] refresh;
    always @(posedge clk)
        if (rst) refresh <= 0;
        else     refresh <= refresh + 1'b1;

    wire [2:0] sel  = refresh[REFRESH_BITS-1 -: 3];
    wire [3:0] code = digits[sel*4 +: 4];

    reg [6:0] pat;                            // active-high {g,f,e,d,c,b,a}
    always @* begin
        case (code)
            4'd0:  pat = 7'b0111111;
            4'd1:  pat = 7'b0000110;
            4'd2:  pat = 7'b1011011;
            4'd3:  pat = 7'b1001111;
            4'd4:  pat = 7'b1100110;
            4'd5:  pat = 7'b1101101;
            4'd6:  pat = 7'b1111101;
            4'd7:  pat = 7'b0000111;
            4'd8:  pat = 7'b1111111;
            4'd9:  pat = 7'b1101111;
            4'd10: pat = 7'b0000000;          // blank
            4'd11: pat = 7'b1000000;          // -
            4'd12: pat = 7'b0111001;          // C
            4'd13: pat = 7'b1100011;          // degree
            4'd14: pat = 7'b1111001;          // E
            default: pat = 7'b1010000;        // r
        endcase
    end

    // register outputs (clean, glitch-free pins)
    always @(posedge clk) begin
        seg <= ~pat;
        dp  <= ~dp_mask[sel];
        an  <= ~(8'b1 << sel);
    end
endmodule
