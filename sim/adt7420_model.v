`timescale 1ns / 1ps
//============================================================================
// adt7420_model.v  --  SIMULATION ONLY behavioural model of the ADT7420
// Implements just what the design uses:
//   * 7-bit address match (ACK), NACK on any other address
//   * write: first data byte sets the register pointer
//   * read : returns reg[ptr], auto-increments on master ACK, stops on NACK
//   * registers: 0x00 temp MSB, 0x01 temp LSB, 0x0B ID (0xCB)
// Open-drain: only pulls SDA low; the testbench supplies the pull-ups.
//============================================================================
module adt7420_model #(
    parameter [6:0] ADDR = 7'h4B
)(
    inout wire scl,
    inout wire sda
);
    reg [15:0] temp_reg = 16'h0000;   // set from the testbench
    reg [7:0]  ptr      = 8'h00;
    reg        sda_lo   = 1'b0;
    assign sda = sda_lo ? 1'b0 : 1'bz;

    localparam IDLE = 0, ADDR_B = 1, ADDR_ACK = 2, WR = 3, WR_ACK = 4,
               RD = 5, RD_ACK = 6;
    integer st = IDLE;
    integer bitcnt = 0;
    reg [7:0] sh;
    reg rw, first_wr, mack;
    integer starts = 0, stops = 0;     // counted for the testbench

    function [7:0] regval(input [7:0] a);
        case (a)
            8'h00:   regval = temp_reg[15:8];
            8'h01:   regval = temp_reg[7:0];
            8'h0B:   regval = 8'hCB;
            default: regval = 8'h00;
        endcase
    endfunction

    // START / repeated START: SDA falls while SCL high
    always @(negedge sda) if (scl === 1'b1) begin
        starts = starts + 1;
        st = ADDR_B; bitcnt = 0; sda_lo <= 1'b0;
    end
    // STOP: SDA rises while SCL high
    always @(posedge sda) if (scl === 1'b1) begin
        stops = stops + 1;
        st = IDLE; sda_lo <= 1'b0;
    end

    // receivers sample on SCL rising edge
    always @(posedge scl) begin
        case (st)
            ADDR_B, WR: begin sh = {sh[6:0], (sda === 1'b0) ? 1'b0 : 1'b1}; bitcnt = bitcnt + 1; end
            RD:         bitcnt = bitcnt + 1;
            RD_ACK:     mack = (sda === 1'b0) ? 1'b0 : 1'b1;
            default: ;
        endcase
    end

    // transmitter changes SDA after SCL falling edge
    always @(negedge scl) begin
        #50;                                         // small hold time
        case (st)
            ADDR_B: if (bitcnt == 8) begin
                if (sh[7:1] == ADDR) begin
                    rw = sh[0]; sda_lo <= 1'b1; st = ADDR_ACK;   // ACK
                end else st = IDLE;                              // NACK (stay released)
            end
            ADDR_ACK: begin
                bitcnt = 0;
                if (rw == 1'b0) begin sda_lo <= 1'b0; first_wr = 1; st = WR; end
                else begin sh = regval(ptr); sda_lo <= ~sh[7]; st = RD; end
            end
            WR: if (bitcnt == 8) begin
                if (first_wr) ptr = sh;
                first_wr = 0; sda_lo <= 1'b1; st = WR_ACK;
            end
            WR_ACK: begin sda_lo <= 1'b0; bitcnt = 0; st = WR; end
            RD: if (bitcnt == 8) begin sda_lo <= 1'b0; st = RD_ACK; end
                else sda_lo <= ~sh[7 - bitcnt];
            RD_ACK: if (mack == 1'b0) begin
                ptr = ptr + 1; sh = regval(ptr); bitcnt = 0;
                sda_lo <= ~sh[7]; st = RD;
            end else begin sda_lo <= 1'b0; st = IDLE; end
            default: sda_lo <= 1'b0;
        endcase
    end
endmodule
