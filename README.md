# I2C-Based Temperature Sensor Interface on Nexys-4 FPGA

An I2C master written in Verilog that reads the on-board **ADT7420** temperature sensor of the Digilent **Nexys-4 DDR / Nexys A7** (Artix-7) and shows the temperature live on the 7-segment display, for example `25.06°C`.

The project covers the full flow: **RTL design → self-checking simulation → synthesis and implementation → hardware test on the FPGA board**.

![I2C read transaction](docs/i2c_read_waveform.png)

---

## Highlights
- **I2C master FSM** written from scratch: START/STOP, 7-bit addressing, **repeated START**, ACK/NACK handling (master ACK + final NACK), and clock stretching
- **Open-drain** SCL/SDA (drive `0` or `Z` only) with 2-flop input synchronizers
- **Single clock domain**: SCL is generated from a 100 MHz tick, never used as a clock
- **Standard-mode timing**: 100 kHz SCL, 5 µs high / 5 µs low (spec ≥ 4.0 / 4.7 µs)
- **Temperature pipeline**: 13-bit two's-complement → °C with 0.01 °C resolution, using double-dabble BCD conversion and an 8-digit multiplexed display
- **Self-checking testbench** with a behavioral ADT7420 model, an I2C bus monitor that decodes the traffic, and automatic PASS/FAIL

---

## System overview

```
                 ┌──────────────────────── top_temp_sensor ────────────────────────┐
  CLK100MHZ ────►│  reset sync      read timer (250 ms)                            │
  CPU_RESETN ───►│                        │ start                                  │
                 │                        ▼                                        │
                 │                  ┌────────────┐   TMP_SCL / TMP_SDA             │       ┌─────────┐
                 │                  │ i2c_master │◄═══════ open-drain ═════════════╪══════►│ ADT7420 │
                 │                  └─────┬──────┘                                 │       │  0x4B   │
                 │                        │ rdata[15:0], done, ack_err             │       └─────────┘
                 │                        ▼                                        │
                 │               temp_raw (last good reading) ─────────────────────┼──► LED[15:0]
                 │                        ▼                                        │
                 │                  temp_to_bcd ──► seg7_driver ───────────────────┼──► SEG / DP / AN
                 └─────────────────────────────────────────────────────────────────┘
```

| Module | Function |
|---|---|
| `rtl/i2c_master.v` | I2C master FSM: performs the full register read sequence |
| `rtl/temp_to_bcd.v` | Raw sensor code → sign + 5 BCD digits (double-dabble) |
| `rtl/seg7_driver.v` | 8-digit time-multiplexed 7-segment driver (active low) |
| `rtl/top_temp_sensor.v` | Read scheduler, result register, display formatting, LEDs |
| `sim/adt7420_model.v` | Behavioral ADT7420 I2C slave (simulation only) |
| `sim/i2c_monitor.v` | Decodes SCL/SDA into readable text (simulation only) |
| `sim/tb_top_temp_sensor.v` | Self-checking testbench |

---

## I2C transaction

To read the temperature, the master writes the register pointer, then issues a **repeated START** and reads 2 bytes:

```
S | 0x96 (0x4B+W) | A | 0x00 (reg ptr) | A | Sr | 0x97 (0x4B+R) | A | MSB | A | LSB | N | P
                    ▲                    ▲                          ▲          ▲         ▲
               slave ACK            slave ACK                  slave ACK   master ACK  master NACK
```
S = START, Sr = repeated START, A = ACK, N = NACK, P = STOP.

### Bit timing
A quarter-period tick (`100 MHz / (4 × 100 kHz)` = every 250 clocks) splits each SCL bit into 4 phases:

| Phase | Action |
|---|---|
| ph0 | pull SCL low, drive the next bit on SDA (SDA changes only while SCL is low) |
| ph1 | release SCL |
| ph2 | wait until SCL reads high (clock stretching), then sample SDA |
| ph3 | pull SCL low |

### Master FSM (Moore)

| # | State | Function |
|---|---|---|
| 0 | `S_IDLE` | bus released; waits for `start` |
| 1 | `S_START` | SDA ↓ while SCL is high |
| 2 | `S_RESTART` | release SDA, then SCL, so a repeated START can follow |
| 3 | `S_TX` | shift out 8 bits, MSB first |
| 4 | `S_RX_ACK` | release SDA, sample the slave's ACK (NACK → `ack_err`, then STOP) |
| 5 | `S_RX` | shift in 8 bits |
| 6 | `S_TX_ACK` | master ACK after the MSB, NACK after the LSB |
| 7 | `S_STOP` | SDA ↑ while SCL is high; pulse `done` |

A `step` counter (0–4) tracks the position in the sequence: `addr+W → reg ptr → addr+R → MSB → LSB`.

### Temperature conversion
In 13-bit mode, the ADT7420 returns `{T[12:0], 3 flag bits}`. T is two's complement with **1 LSB = 0.0625 °C**:

```
0x0C88  →  T = 0x0C88 >> 3 = 401  →  401 × 0.0625 = 25.06 °C
display value (hundredths) = |T| × 25 / 4   →  BCD via double-dabble
```

---

## RTL simulation

### Testbench strategy
- **DUT 1**: top level + ADT7420 model at `0x4B`. The testbench loads 25.06, −10.50, 125.75, 0.00 and −0.06 °C and checks both the value read over I2C and the 7-segment digits.
- **DUT 2**: top level with **no device** at `0x4B`. The master must detect the NACK, send STOP, and show `Err`.
- **Protocol checks:** exactly 2 STARTs and 1 STOP per read; SCL high/low times against the I2C spec.
- **Pull-ups** are modeled with `tri1` nets, so the open-drain behavior matches the board.

### Running it
**Vivado:**
1. Add `sim/*.v` as simulation sources and set `tb_top_temp_sensor` as the simulation top.
2. Run *Run Behavioral Simulation*.
3. In the Tcl console:
   ```tcl
   source sim/wave_setup.tcl   ;# clean waveform view of one read, runs to 1.5 ms
   run all                     ;# finish all tests
   ```

**Icarus Verilog:**
```bash
cd sim && ./run_sim.sh
```

### Results
Console output (Vivado XSim 2025.2):
```
=== First I2C read, decoded ===
[sensor]    1.005 ms  START
[sensor]    1.095 ms  0x96  address 0x4b + WRITE  <-  ACK
[sensor]    1.185 ms  0x00  register pointer       <-  ACK
[sensor]    1.203 ms  REPEATED START (Sr)
[sensor]    1.293 ms  0x97  address 0x4b + READ   <-  ACK
[sensor]    1.383 ms  0x0c  data MSB from sensor  -> master  ACK
[sensor]    1.473 ms  0x88  data LSB from sensor  -> master NACK
[sensor]    1.488 ms  STOP
[no-dev]    1.095 ms  0x96  address 0x4b + WRITE  <- NACK
[no-dev]    1.110 ms  STOP

=== Test results ===
PASS 25.0625C   raw=0x0c88  display='  25.06oC'
PASS -10.5C     raw=0xfac0  display=' -10.50oC'
PASS 125.75C    raw=0x3ee0  display=' 125.75oC'
PASS 0C         raw=0x0000  display='   0.00oC'
PASS -0.0625C   raw=0xfff8  display='  -0.06oC'
PASS NACK test: no device -> ack_err=1, display='   Err   ', LED15=1
SCL min high = 5.00 us (spec >= 4.0), min low = 5.00 us (spec >= 4.7)

*** ALL TESTS PASSED ***
```

### Waveform: complete read transaction
![Full read in Vivado](docs/vivado_full_read.png)

- **0–1 ms:** the bus is idle (both lines high) until the 250 ms scheduler, shortened to 1 ms for simulation, fires.
- **`state`** follows `1 → 3 → 4 → 3 → 4 → 2 → 1 → 3 → 4 → 5 → 6 → 5 → 6 → 7 → 0`.
- **`step`** advances `0 → 1 → 2 → 3 → 4`, one step per byte.
- **`rdata`** becomes `0C00` after the MSB and `0C88` after the LSB.
- **`done`** pulses once and **`temp_raw`** updates to `0C88` (25.06 °C).
- **`ack_err`** stays 0: every byte was acknowledged.

### Waveform: START condition and address byte
![START and address byte](docs/vivado_start_address_byte.png)

- **START:** SDA falls while SCL is high (`state` 0 → 1), then SCL goes low and the FSM enters `S_TX` (3).
- **Address byte `0x96` = `1001011_0`** (address 0x4B + write), sent MSB first. SDA read at each SCL high pulse gives `1 0 0 1 0 1 1 0`.
- SDA changes **only while SCL is low**, and each bit lasts **10 µs** (100 kHz).
- `bitcnt` counts `7 → 0`, and `shreg` shifts left each bit (`96 → 2C → 58 → B0 → 60 → C0 → 80 → 00`). Its MSB is always the bit on SDA.

---

## FPGA implementation

| Item | Value |
|---|---|
| Board | Digilent Nexys-4 DDR / Nexys A7 |
| Device | Artix-7 `xc7a100tcsg324-1` |
| Clock | 100 MHz (E3) |
| Sensor | ADT7420 at I2C address `0x4B`: SCL = C14, SDA = C15 |
| Constraints | `constraints/nexys4_ddr_nexys_a7.xdc` (original Nexys 4: `nexys4_original.xdc`) |

<!-- TODO: fill in from Vivado: Reports → Report Utilization / Report Timing Summary -->
| Resource | Used |
|---|---|
| LUTs | _fill in_ |
| Flip-flops | _fill in_ |
| WNS @ 100 MHz | _fill in_ ns |

### Build
1. Create a Vivado RTL project for part `xc7a100tcsg324-1`.
2. Add `rtl/*.v` and set `top_temp_sensor` as the top module.
3. Add the XDC.
4. Run Synthesis → Implementation → Generate Bitstream.
5. Program the device from the Hardware Manager.

### Hardware test
- The display shows the live temperature, refreshed every 250 ms.
- Touching the sensor raises the reading within seconds; releasing it lets the reading fall back.
- `LED14` toggles on every completed read; `LED15` indicates an I2C NACK (sensor not responding).
- `CPU_RESET` resets the design.

<!-- TODO: add your own photo/video and the reading you observed -->
| | |
|---|---|
| Board photo | `docs/board_photo.jpg` _(add your photo)_ |
| Room temperature reading | _fill in_ °C |
| Reading while touching the sensor | _fill in_ °C |

---

## Repository structure
```
├── rtl/            synthesizable Verilog (i2c_master, temp_to_bcd, seg7_driver, top_temp_sensor)
├── sim/            sensor model, bus monitor, self-checking testbench, wave_setup.tcl, run_sim.sh
├── constraints/    XDC files for Nexys-4 DDR / A7 and the original Nexys-4
└── docs/           waveform screenshots and a detailed step-by-step guide (GUIDE.md)
```

## Future work
- 16-bit resolution mode: configuration register `0x03`, which needs an I2C write path
- Power-on self-test using the ID register (`0x0B` = `0xCB`)
- UART output for logging; °C/°F switch; over-temperature alarm on `TMP_INT`
- Generic N-byte read/write master with 400 kHz fast mode

## Tools
Verilog-2001 · Vivado 2025.2 (XSim, synthesis, implementation) · Icarus Verilog · GTKWave

## References
- Analog Devices ADT7420 datasheet
- Digilent Nexys-4 DDR reference manual
- NXP UM10204, *I2C-bus specification and user manual*
