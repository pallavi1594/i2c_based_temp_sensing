`timescale 1ns / 1ps
//============================================================================
// tb_top_temp_sensor.v  --  self-checking testbench
//  DUT 1: top + ADT7420 model at 0x4B  -> read several temperatures
//  DUT 2: top + model at wrong address -> must report ACK error ("Err")
//  Also checks I2C timing (SCL high >= 4.0us, low >= 4.7us) and that
//  every read is START, repeated START, STOP.
//============================================================================
module tb_top_temp_sensor;
    reg clk = 0, resetn = 0;
    always #5 clk = ~clk;                       // 100 MHz

    // ---------------- DUT 1 (correct address) ----------------
    tri1 scl, sda;                              // tri1 = pull-up resistors
    wire [15:0] led;  wire [6:0] seg; wire dp; wire [7:0] an;

    top_temp_sensor #(.READ_PERIOD(100_000), .REFRESH_BITS(6)) dut (
        .CLK100MHZ(clk), .CPU_RESETN(resetn),
        .TMP_SCL(scl), .TMP_SDA(sda),
        .LED(led), .SEG(seg), .DP(dp), .AN(an));

    adt7420_model #(.ADDR(7'h4B)) sensor (.scl(scl), .sda(sda));

    // ---------------- DUT 2 (no device at 0x4B) ----------------
    tri1 scl2, sda2;
    wire [15:0] led2; wire [6:0] seg2; wire dp2; wire [7:0] an2;
    top_temp_sensor #(.READ_PERIOD(100_000), .REFRESH_BITS(6)) dut2 (
        .CLK100MHZ(clk), .CPU_RESETN(resetn),
        .TMP_SCL(scl2), .TMP_SDA(sda2),
        .LED(led2), .SEG(seg2), .DP(dp2), .AN(an2));
    adt7420_model #(.ADDR(7'h48)) other (.scl(scl2), .sda(sda2));

    // readable text log of the first transaction on each bus
    i2c_monitor #(.MAX_READS(1), .TAG("sensor")) mon1 (.scl(scl),  .sda(sda));
    i2c_monitor #(.MAX_READS(1), .TAG("no-dev")) mon2 (.scl(scl2), .sda(sda2));

    // ---------------- helpers ----------------
    integer errors = 0;

    function [7:0] ch(input [3:0] c);           // digit code -> ASCII
        case (c)
            10: ch = " "; 11: ch = "-"; 12: ch = "C"; 13: ch = "o";
            14: ch = "E"; 15: ch = "r"; default: ch = "0" + c;
        endcase
    endfunction

    // 9-char display string: 8 digits plus '.' after the 4th digit when lit
    // ("o" stands for the degree sign)
    function [71:0] disp(input [31:0] d, input [7:0] dpm);
        integer k;
        begin
            disp = 0;
            for (k = 7; k >= 0; k = k - 1) begin
                disp = {disp[63:0], ch(d[k*4 +: 4])};
                if (k == 4 && dpm[4]) disp = {disp[63:0], "."};
            end
            if (!dpm[4]) disp = {" ", disp[63:0]};  // keep width when no dot
        end
    endfunction

    task wait_reads(input integer n);
        integer k;
        for (k = 0; k < n; k = k + 1) @(posedge dut.u_i2c.done);
    endtask

    task check_temp(input [15:0] raw, input [71:0] expect_str, input [8*16:1] name);
        integer s0, p0;
        begin
            sensor.temp_reg = raw;
            wait_reads(1);                       // a read already in flight may be stale
            #1000;                               // let that read's STOP edge pass
            s0 = sensor.starts; p0 = sensor.stops;
            wait_reads(1);
            #1000;
            if (dut.temp_raw !== raw) begin
                $display("FAIL %0s: read 0x%h, expected 0x%h", name, dut.temp_raw, raw);
                errors = errors + 1;
            end else if (disp(dut.digits, dut.dp_mask) !== expect_str) begin
                $display("FAIL %0s: display '%s', expected '%s'", name, disp(dut.digits, dut.dp_mask), expect_str);
                errors = errors + 1;
            end else
                $display("PASS %-10s raw=0x%h  display='%s'  (dot after 4th char)", name, raw, disp(dut.digits, dut.dp_mask));
            if (sensor.starts - s0 != 2 || sensor.stops - p0 != 1) begin
                $display("FAIL %0s: expected 2 STARTs + 1 STOP per read, saw %0d + %0d",
                         name, sensor.starts - s0, sensor.stops - p0);
                errors = errors + 1;
            end
        end
    endtask

    // ---------------- I2C timing checker (standard mode) ----------------
    realtime t_rise = 0, t_fall = 0;
    realtime min_high = 1e9, min_low = 1e9;
    always @(posedge scl) begin
        t_rise = $realtime;
        if (t_fall > 0 && (t_rise - t_fall) < min_low) min_low = t_rise - t_fall;
    end
    always @(negedge scl) begin
        t_fall = $realtime;
        if (t_rise > 0 && (t_fall - t_rise) < min_high) min_high = t_fall - t_rise;
    end

    // ---------------- stimulus ----------------
    initial begin
        $dumpfile("tb_top_temp_sensor.vcd");
        $dumpvars(1, tb_top_temp_sensor);   // bus pins + LEDs
        $dumpvars(1, tb_top_temp_sensor.dut.u_i2c);  // master FSM

        sensor.temp_reg = 16'h0C88;              // 25.06 C for the first read
        #200 resetn = 1;
        $display("");
        $display("=== First I2C read, decoded ===");
        $display("[sensor] = bus with the ADT7420 model at 0x4B (temperature 25.06 C)");
        $display("[no-dev] = bus with no device at 0x4B (master must see NACK)");
        @(posedge dut.u_i2c.done); #1000;
        $display("");
        $display("=== Test results ===");

        //            raw register        expected display     name
        check_temp(16'h0C88,           "  25.06oC",         "25.0625C");   // T=401
        check_temp(16'hFAC0,           " -10.50oC",         "-10.5C");     // T=-168
        check_temp(16'h3EE0,           " 125.75oC",         "125.75C");    // T=2012
        check_temp(16'h0000,           "   0.00oC",       "0C");
        check_temp(16'hFFF8,           "  -0.06oC",         "-0.0625C");   // T=-1

        // wrong address -> ACK error, "Err" on display
        @(posedge dut2.u_i2c.done); @(posedge dut2.u_i2c.done); @(posedge clk);
        if (dut2.err_flag !== 1'b1 || disp(dut2.digits, dut2.dp_mask) !== "   Err   ") begin
            $display("FAIL NACK test: err=%b display='%s'", dut2.err_flag, disp(dut2.digits, dut2.dp_mask));
            errors = errors + 1;
        end else
            $display("PASS NACK test: no device -> ack_err=1, display='%s', LED15=%b",
                     disp(dut2.digits, dut2.dp_mask), led2[15]);

        $display("SCL min high = %0.2f us (spec >= 4.0), min low = %0.2f us (spec >= 4.7)",
                 min_high/1000.0, min_low/1000.0);
        if (min_high < 4000 || min_low < 4700) begin
            $display("FAIL SCL timing"); errors = errors + 1;
        end

        if (errors == 0) $display("\n*** ALL TESTS PASSED ***\n");
        else             $display("\n*** %0d TEST(S) FAILED ***\n", errors);
        $finish;
    end

    initial begin #50_000_000; $display("TIMEOUT"); $finish; end
endmodule
