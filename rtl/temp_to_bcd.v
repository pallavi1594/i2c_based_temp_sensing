`timescale 1ns / 1ps
//============================================================================
// temp_to_bcd.v
// Converts the ADT7420 16-bit temperature register (default 13-bit mode)
// into sign + 5 BCD digits of hundredths of a degree C.
//
//   13-bit mode: temp register = {T[12:0], 3 flag bits}
//                T is two's complement, 1 LSB = 0.0625 C (1/16 C)
//   hundredths  = |T| * 6.25 = (|T| * 25) / 4   (rounded)
//   e.g. T = 401  ->  401 * 6.25 = 2506  -> "25.06"
//
// Binary -> BCD uses the double-dabble (shift-add-3) algorithm, purely
// combinational; it synthesizes to a small tree of adders.
//============================================================================
module temp_to_bcd (
    input  wire [15:0] temp_raw,
    output wire        neg,
    output reg  [3:0]  d_hund,     // hundreds of degrees
    output reg  [3:0]  d_tens,
    output reg  [3:0]  d_ones,
    output reg  [3:0]  d_tenth,
    output reg  [3:0]  d_hundth
);
    wire signed [12:0] t13 = temp_raw[15:3];
    assign neg = t13[12];
    wire [12:0] mag  = neg ? (~t13 + 13'd1) : t13;
    wire [16:0] x25  = mag * 17'd25;
    wire [14:0] hundredths = (x25 + 17'd2) >> 2;     // max 25600 (256.00 C)

    // double dabble: 15 binary bits -> 5 BCD digits (20 bits)
    integer i;
    reg [34:0] sr;                                   // {bcd[19:0], bin[14:0]}
    always @* begin
        sr = {20'd0, hundredths};
        for (i = 0; i < 15; i = i + 1) begin
            if (sr[18:15] >= 5) sr[18:15] = sr[18:15] + 4'd3;
            if (sr[22:19] >= 5) sr[22:19] = sr[22:19] + 4'd3;
            if (sr[26:23] >= 5) sr[26:23] = sr[26:23] + 4'd3;
            if (sr[30:27] >= 5) sr[30:27] = sr[30:27] + 4'd3;
            if (sr[34:31] >= 5) sr[34:31] = sr[34:31] + 4'd3;
            sr = sr << 1;
        end
        d_hund   = sr[34:31];
        d_tens   = sr[30:27];
        d_ones   = sr[26:23];
        d_tenth  = sr[22:19];
        d_hundth = sr[18:15];
    end
endmodule
