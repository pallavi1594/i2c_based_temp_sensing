`timescale 1ns / 1ps
//============================================================================
// i2c_monitor.v  --  SIMULATION ONLY
// Watches SCL/SDA and prints the decoded I2C traffic as readable text, e.g.
//      1.005 ms  START
//      1.095 ms  0x96  address 0x4B + WRITE   <- ACK
//      ...
// Prints only the first MAX_READS transactions to keep the log short.
//============================================================================
module i2c_monitor #(
    parameter integer MAX_READS = 1,
    parameter         TAG       = "bus"     // printed at the start of every line
)(
    input wire scl,
    input wire sda
);
    integer bits  = 0;      // bits received in the current byte (0..9)
    integer nbyte = 0;      // bytes since the last START / repeated START
    integer reads = 0;
    reg [8:0] sh;
    reg       rd  = 1'b0;   // direction of the current transfer
    reg       busy = 1'b0;  // between START and STOP
    reg       on  = 1'b1;

    // START or repeated START: SDA falls while SCL is high
    always @(negedge sda) if (scl === 1'b1 && on) begin
        if (busy) $display("[%0s] %8.3f ms  REPEATED START (Sr)", TAG, $realtime/1e6);
        else      $display("[%0s] %8.3f ms  START", TAG, $realtime/1e6);
        busy = 1'b1; bits = 0; nbyte = 0;
    end

    // STOP: SDA rises while SCL is high
    always @(posedge sda) if (scl === 1'b1 && on && busy) begin
        $display("[%0s] %8.3f ms  STOP", TAG, $realtime/1e6);
        
        busy = 1'b0; bits = 0; nbyte = 0;
        reads = reads + 1;
        if (reads >= MAX_READS) on = 1'b0;
    end

    // sample on every SCL rising edge; 9 bits = 8 data bits + ACK/NACK
    always @(posedge scl) if (on && busy) begin
        sh   = {sh[7:0], (sda === 1'b0) ? 1'b0 : 1'b1};
        bits = bits + 1;
        if (bits == 9) begin
            if (nbyte == 0) begin
                rd = sh[1];
                $display("[%0s] %8.3f ms  0x%h  address 0x%h + %s  <- %s", TAG, $realtime/1e6,
                         sh[8:1], sh[8:2], rd ? "READ " : "WRITE", sh[0] ? "NACK" : "ACK");
            end else if (!rd)
                $display("[%0s] %8.3f ms  0x%h  register pointer       <- %s", TAG, $realtime/1e6,
                         sh[8:1], sh[0] ? "NACK" : "ACK");
            else
                $display("[%0s] %8.3f ms  0x%h  data %s from sensor  -> master %s", TAG, $realtime/1e6,
                         sh[8:1], (nbyte == 1) ? "MSB" : "LSB", sh[0] ? "NACK" : "ACK");
            nbyte = nbyte + 1;
            bits  = 0;
        end
    end
endmodule
