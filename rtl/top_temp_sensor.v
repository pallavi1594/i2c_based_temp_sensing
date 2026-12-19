`timescale 1ns / 1ps
//============================================================================
// top_temp_sensor.v  --  Nexys-4 / Nexys-4 DDR / Nexys A7
// Reads the on-board ADT7420 temperature sensor over I2C every 250 ms and
// shows it on the 7-segment display, e.g.   " 25.06 °C"
//
// LEDs (debug):
//   LED[12:0] = raw 13-bit temperature code (1 LSB = 0.0625 C)
//   LED[14]   = toggles on every completed read (heartbeat)
//   LED[15]   = ACK error (sensor did not answer)
//============================================================================
module top_temp_sensor #(
    parameter integer CLK_HZ       = 100_000_000,
    parameter integer SCL_HZ       = 100_000,
    parameter integer READ_PERIOD  = 25_000_000,  // clocks between reads (250 ms)
    parameter integer REFRESH_BITS = 20,
    parameter [6:0]   SENSOR_ADDR  = 7'h4B        // ADT7420 on Nexys-4 boards
)(
    input  wire        CLK100MHZ,
    input  wire        CPU_RESETN,                // red button, active low
    inout  wire        TMP_SCL,
    inout  wire        TMP_SDA,
    output wire [15:0] LED,
    output wire [6:0]  SEG,                       // SEG[0]=CA ... SEG[6]=CG
    output wire        DP,
    output wire [7:0]  AN
);
    // --------------------------------------------------------------
    // Reset synchronizer (button is asynchronous)
    // --------------------------------------------------------------
    reg [1:0] rst_sync = 2'b11;
    always @(posedge CLK100MHZ) rst_sync <= {rst_sync[0], ~CPU_RESETN};
    wire rst = rst_sync[1];

    // --------------------------------------------------------------
    // Read scheduler: start a read every READ_PERIOD clocks.
    // (First conversion after power-up takes ~240 ms; 250 ms covers it.)
    // --------------------------------------------------------------
    reg [31:0] timer;
    reg        start;
    wire       busy, done, ack_err;
    wire [15:0] rdata;

    always @(posedge CLK100MHZ) begin
        start <= 1'b0;
        if (rst) timer <= 0;
        else if (timer == READ_PERIOD - 1) begin
            timer <= 0;
            if (!busy) start <= 1'b1;
        end else timer <= timer + 1;
    end

    i2c_master #(.CLK_HZ(CLK_HZ), .SCL_HZ(SCL_HZ)) u_i2c (
        .clk(CLK100MHZ), .rst(rst),
        .start(start), .dev_addr(SENSOR_ADDR), .reg_addr(8'h00),  // 0x00 = temp MSB
        .busy(busy), .done(done), .ack_err(ack_err), .rdata(rdata),
        .scl(TMP_SCL), .sda(TMP_SDA)
    );

    // keep the last good reading
    reg [15:0] temp_raw;
    reg        err_flag, heartbeat;
    always @(posedge CLK100MHZ) begin
        if (rst) begin
            temp_raw <= 16'd0; err_flag <= 1'b0; heartbeat <= 1'b0;
        end else if (done) begin
            heartbeat <= ~heartbeat;
            err_flag  <= ack_err;
            if (!ack_err) temp_raw <= rdata;
        end
    end

    // --------------------------------------------------------------
    // Convert and display
    // --------------------------------------------------------------
    wire       neg;
    wire [3:0] h, t, o, f1, f2;
    temp_to_bcd u_bcd (.temp_raw(temp_raw), .neg(neg),
                       .d_hund(h), .d_tens(t), .d_ones(o),
                       .d_tenth(f1), .d_hundth(f2));

    localparam [3:0] BLK = 4'd10, MINUS = 4'd11, C_ = 4'd12,
                     DEG = 4'd13, E_ = 4'd14, R_ = 4'd15;

    // leading-zero blanking; the minus sign sits right before the first digit
    wire [3:0] d7 = (neg && h != 0)           ? MINUS : BLK;
    wire [3:0] dh = (h != 0)                  ? h :
                    (neg && t != 0)           ? MINUS : BLK;
    wire [3:0] dt = (h != 0 || t != 0)        ? t :
                    neg                       ? MINUS : BLK;

    wire [31:0] digits = err_flag
        ? {BLK, BLK, E_, R_, R_, BLK, BLK, BLK}                 // "  Err   "
        : {d7, dh, dt, o, f1, f2, DEG, C_};                     // " -10.50°C"
    wire [7:0]  dp_mask = err_flag ? 8'b0 : 8'b0001_0000;       // dot after ones

    seg7_driver #(.REFRESH_BITS(REFRESH_BITS)) u_seg (
        .clk(CLK100MHZ), .rst(rst), .digits(digits), .dp_mask(dp_mask),
        .seg(SEG), .dp(DP), .an(AN)
    );

    assign LED = {err_flag, heartbeat, 1'b0, temp_raw[15:3]};
endmodule
