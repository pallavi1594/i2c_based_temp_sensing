`timescale 1ns / 1ps
//============================================================================
// i2c_master.v
// I2C master that reads a 16-bit register from a slave:
//
//   START | DEV_ADDR+W | ACK | REG_ADDR | ACK |
//   Sr    | DEV_ADDR+R | ACK | MSB | master ACK | LSB | master NACK | STOP
//
// Design points (what differs from simple "textbook" demos):
//  * Everything runs on the system clock. SCL is produced from a
//    quarter-period tick, never used as a clock inside the FPGA.
//  * Open-drain outputs: the master only ever pulls a line LOW or releases
//    it (high-Z). Pull-up resistors make the line high.
//  * SCL/SDA inputs pass through a 2-flop synchronizer.
//  * Supports slave clock stretching (waits while SCL is held low).
//  * Repeated START before the read, NACK on the last byte, then STOP.
//
// One SCL bit period = 4 phases (each phase = 1 quarter tick):
//   ph0: SCL low , put next bit on SDA
//   ph1: release SCL (goes high)
//   ph2: SCL high, sample SDA (waits here if a slave stretches SCL)
//   ph3: pull SCL low
//============================================================================
module i2c_master #(
    parameter integer CLK_HZ = 100_000_000,  // system clock
    parameter integer SCL_HZ = 100_000       // I2C standard mode
)(
    input  wire        clk,
    input  wire        rst,        // synchronous, active high
    input  wire        start,      // 1-cycle pulse: begin a read
    input  wire [6:0]  dev_addr,   // 7-bit slave address
    input  wire [7:0]  reg_addr,   // register to read (MSB first)
    output reg         busy,
    output reg         done,       // 1-cycle pulse when transaction ends
    output reg         ack_err,    // 1 = slave did not ACK
    output reg  [15:0] rdata,      // {first byte, second byte}
    inout  wire        scl,
    inout  wire        sda
);
    // ------------------------------------------------------------------
    // Quarter-period tick generator
    // ------------------------------------------------------------------
    localparam integer QDIV = CLK_HZ / (4 * SCL_HZ);   // 250 for 100MHz/100kHz
    reg [15:0] qcnt;
    wire       qtick = (qcnt == QDIV - 1);

    // ------------------------------------------------------------------
    // Open-drain pin drivers + input synchronizers
    // ------------------------------------------------------------------
    reg scl_lo, sda_lo;                    // 1 = pull line low
    assign scl = scl_lo ? 1'b0 : 1'bz;
    assign sda = sda_lo ? 1'b0 : 1'bz;

    reg [1:0] scl_sync, sda_sync;
    always @(posedge clk) begin
        scl_sync <= {scl_sync[0], scl};
        sda_sync <= {sda_sync[0], sda};
    end
    wire scl_in = scl_sync[1];
    wire sda_in = sda_sync[1];

    // ------------------------------------------------------------------
    // FSM (Moore: pin outputs depend only on state/phase)
    // ------------------------------------------------------------------
    localparam [2:0] S_IDLE    = 3'd0,
                     S_START   = 3'd1,   // START condition
                     S_RESTART = 3'd2,   // prepare bus for repeated START
                     S_TX      = 3'd3,   // send 8 bits
                     S_RX_ACK  = 3'd4,   // read slave's ACK bit
                     S_RX      = 3'd5,   // receive 8 bits
                     S_TX_ACK  = 3'd6,   // send ACK / NACK
                     S_STOP    = 3'd7;   // STOP condition

    // Transaction step (which byte of the sequence we are on)
    localparam [2:0] STEP_ADDR_W = 3'd0,
                     STEP_REG    = 3'd1,
                     STEP_ADDR_R = 3'd2,
                     STEP_MSB    = 3'd3,
                     STEP_LSB    = 3'd4;

    reg [2:0] state;
    reg [1:0] ph;
    reg [2:0] step;
    reg [2:0] bitcnt;
    reg [7:0] shreg;
    reg       ack_bit;

    always @(posedge clk) begin
        if (rst) begin
            state   <= S_IDLE;
            ph      <= 2'd0;
            step    <= STEP_ADDR_W;
            bitcnt  <= 3'd0;
            shreg   <= 8'd0;
            ack_bit <= 1'b1;
            scl_lo  <= 1'b0;
            sda_lo  <= 1'b0;
            busy    <= 1'b0;
            done    <= 1'b0;
            ack_err <= 1'b0;
            rdata   <= 16'd0;
            qcnt    <= 16'd0;
        end else begin
            done <= 1'b0;

            // quarter tick counter runs only during a transaction
            if (state == S_IDLE || qtick) qcnt <= 16'd0;
            else                          qcnt <= qcnt + 16'd1;

            if (state == S_IDLE) begin
                scl_lo <= 1'b0;                 // bus released (both high)
                sda_lo <= 1'b0;
                if (start) begin
                    state   <= S_START;
                    ph      <= 2'd0;
                    step    <= STEP_ADDR_W;
                    ack_err <= 1'b0;
                    busy    <= 1'b1;
                end
            end else if (qtick) begin
                case (state)
                // ---------------------------------------------------------
                S_START: case (ph)
                    2'd0: begin scl_lo <= 1'b0; sda_lo <= 1'b0; ph <= 2'd1; end
                    2'd1: begin sda_lo <= 1'b1; ph <= 2'd2; end   // SDA falls, SCL high
                    2'd2: begin ph <= 2'd3; end                   // hold time
                    2'd3: begin
                        scl_lo <= 1'b1;                           // SCL low
                        shreg  <= {dev_addr, (step == STEP_ADDR_R)};
                        bitcnt <= 3'd7;
                        state  <= S_TX;
                        ph     <= 2'd0;
                    end
                endcase
                // ---------------------------------------------------------
                S_RESTART: case (ph)
                    2'd0: begin sda_lo <= 1'b0; ph <= 2'd1; end   // release SDA (SCL low)
                    2'd1: begin scl_lo <= 1'b0; ph <= 2'd2; end   // release SCL
                    default: if (scl_in) begin                    // SCL really high?
                        state <= S_START;                         // then make START
                        ph    <= 2'd0;
                    end
                endcase
                // ---------------------------------------------------------
                S_TX, S_RX_ACK, S_RX, S_TX_ACK: case (ph)
                    2'd0: begin
                        scl_lo <= 1'b1;
                        case (state)
                            S_TX:     sda_lo <= ~shreg[7];               // data bit
                            S_TX_ACK: sda_lo <= (step != STEP_LSB);      // ACK=low, NACK=release
                            default:  sda_lo <= 1'b0;                    // release, slave drives
                        endcase
                        ph <= 2'd1;
                    end
                    2'd1: begin scl_lo <= 1'b0; ph <= 2'd2; end
                    2'd2: if (scl_in) begin                             // clock stretching
                        if (state == S_RX)     shreg   <= {shreg[6:0], sda_in};
                        if (state == S_RX_ACK) ack_bit <= sda_in;
                        ph <= 2'd3;
                    end
                    2'd3: begin
                        scl_lo <= 1'b1;
                        ph     <= 2'd0;
                        case (state)
                        S_TX:
                            if (bitcnt == 3'd0) state <= S_RX_ACK;
                            else begin
                                bitcnt <= bitcnt - 3'd1;
                                shreg  <= {shreg[6:0], 1'b0};
                            end
                        S_RX_ACK:
                            if (ack_bit) begin                  // NACK from slave
                                ack_err <= 1'b1;
                                state   <= S_STOP;
                            end else case (step)
                                STEP_ADDR_W: begin
                                    step <= STEP_REG; shreg <= reg_addr;
                                    bitcnt <= 3'd7; state <= S_TX;
                                end
                                STEP_REG: begin
                                    step <= STEP_ADDR_R; state <= S_RESTART;
                                end
                                default: begin                  // STEP_ADDR_R
                                    step <= STEP_MSB; bitcnt <= 3'd7; state <= S_RX;
                                end
                            endcase
                        S_RX:
                            if (bitcnt == 3'd0) begin
                                if (step == STEP_MSB) rdata[15:8] <= shreg;
                                else                  rdata[7:0]  <= shreg;
                                state <= S_TX_ACK;
                            end else bitcnt <= bitcnt - 3'd1;
                        default: // S_TX_ACK
                            if (step == STEP_MSB) begin
                                step <= STEP_LSB; bitcnt <= 3'd7; state <= S_RX;
                            end else state <= S_STOP;
                        endcase
                    end
                endcase
                // ---------------------------------------------------------
                S_STOP: case (ph)
                    2'd0: begin scl_lo <= 1'b1; sda_lo <= 1'b1; ph <= 2'd1; end  // SDA low
                    2'd1: begin scl_lo <= 1'b0; ph <= 2'd2; end                  // SCL high
                    2'd2: if (scl_in) ph <= 2'd3;
                    2'd3: begin
                        sda_lo <= 1'b0;                  // SDA rises while SCL high = STOP
                        state  <= S_IDLE;
                        busy   <= 1'b0;
                        done   <= 1'b1;
                    end
                endcase
                default: state <= S_IDLE;
                endcase
            end
        end
    end
endmodule
