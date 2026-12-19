# I2C Temperature Sensor Interface on the Nexys-4 FPGA

A Verilog I2C master reads the on-board **ADT7420** temperature sensor every 250 ms and shows the result on the 7-segment display, for example `25.06°C`.

Verified with a self-checking testbench (including a behavioral ADT7420 model and I2C timing checks) and synthesized for Artix-7.

![I2C read transaction](i2c_read_waveform.png)

---

## Contents
1. [Which board do you have?](#1-which-board-do-you-have)
2. [How the sensor works](#2-how-the-sensor-works)
3. [Design architecture](#3-design-architecture)
4. [Module walkthrough](#4-module-walkthrough)
5. [Step 1: Simulate](#5-step-1-simulate)
6. [Step 2: Build in Vivado](#6-step-2-build-in-vivado)
7. [Step 3: Test on the board](#7-step-3-test-on-the-board)
8. [Debugging with the ILA](#8-debugging-with-the-ila)
9. [Extensions](#9-extensions)
10. [Interview questions you should be able to answer](#10-interview-questions-you-should-be-able-to-answer)

```
nexys4_i2c_temp/
├── rtl/
│   ├── i2c_master.v          I2C master FSM (open-drain, repeated START, NACK)
│   ├── temp_to_bcd.v         raw code -> sign + 5 BCD digits (double-dabble)
│   ├── seg7_driver.v         8-digit multiplexed 7-segment driver
│   └── top_temp_sensor.v     top level: scheduler + master + display + LEDs
├── sim/
│   ├── adt7420_model.v       behavioral sensor model (simulation only)
│   ├── i2c_monitor.v         prints the decoded I2C traffic as text
│   ├── tb_top_temp_sensor.v  self-checking testbench
│   ├── wave_setup.tcl        one-command clean waveform view in Vivado
│   └── run_sim.sh            Icarus Verilog run script
├── constraints/
│   ├── nexys4_ddr_nexys_a7.xdc
│   └── nexys4_original.xdc
└── docs/i2c_read_waveform.png
```

---

## 1. Which board do you have?

Look at the silkscreen on the board. The sensor and display pins differ between versions, and using the wrong XDC file is the most common reason "nothing works".

| Board label | Vivado part | XDC to use |
|---|---|---|
| **Nexys 4 DDR** | `xc7a100tcsg324-1` | `nexys4_ddr_nexys_a7.xdc` |
| **Nexys A7-100T** | `xc7a100tcsg324-1` | `nexys4_ddr_nexys_a7.xdc` |
| **Nexys A7-50T** | `xc7a50ticsg324-1L` | `nexys4_ddr_nexys_a7.xdc` |
| **Nexys 4** (no "DDR") | `xc7a100tcsg324-1` | `nexys4_original.xdc` (check against Digilent's master XDC) |

Sensor pins: Nexys 4 DDR and Nexys A7 use **SCL = C14, SDA = C15**. The original Nexys 4 uses **SCL = F16, SDA = G16**.

---

## 2. How the sensor works

**ADT7420** facts used in this design:

- **I2C address:** `0x4B` (7-bit). On the wire, the address byte is `0x96` for a write and `0x97` for a read.
- **Temperature register:** `0x00` holds the MSB and `0x01` the LSB. A 2-byte read starting at `0x00` returns both.
- **Default format (13-bit):** `{T[12:0], 3 flag bits}`. T is in two's complement, and **1 LSB = 0.0625 °C**.
  - `0x0C88` → T = `0x0C88 >> 3` = 401 → 401 × 0.0625 = **25.06 °C**
  - `0xFAC0` → T = −168 → **−10.50 °C**
- Out of reset the sensor converts continuously. The first conversion takes about 240 ms, so reading every 250 ms is safe.

**To read a register, the master first writes the register pointer, then issues a repeated START and reads:**

```
S | 0x4B W | A | 0x00 (pointer) | A | Sr | 0x4B R | A | MSB | A(master) | LSB | N(master) | P
```
S = START, Sr = repeated START, A = ACK, N = NACK, P = STOP. The master **NACKs the last byte** so the slave releases SDA, then sends STOP.

---

## 3. Design architecture

```
             ┌──────────────── top_temp_sensor ─────────────────────────┐
CLK100MHZ ──►│ reset sync                                               │
CPU_RESETN ─►│     │                                                    │
             │ read timer ──start──► i2c_master ◄══ TMP_SCL/TMP_SDA ══►│◄► ADT7420
             │ (250 ms)               │ rdata, done, ack_err             │
             │                        ▼                                  │
             │                  temp_raw register (last good reading)    │──► LED[15:0]
             │                        ▼                                  │
             │                  temp_to_bcd ──► digit codes ──► seg7_driver ──► SEG, DP, AN
             └──────────────────────────────────────────────────────────┘
```

Design rules followed throughout:

1. **One clock domain.** Everything runs on the 100 MHz clock. SCL is an *output* produced from a tick and is never used as a clock inside the FPGA.
2. **Open-drain I/O.** The FPGA only drives `0` or `Z` on SCL and SDA, and pull-ups make the lines high. This is how I2C is defined electrically, and it lets the slave pull SDA low for ACK without a short circuit.
3. **Synchronized inputs.** SCL and SDA pass through two flip-flops before the FSM uses them, which avoids metastability.
4. **Registered outputs** for the display, so the pins are glitch-free.

---

## 4. Module walkthrough

### 4.1 `i2c_master.v`: the core

**Timing.** `QDIV = CLK_HZ / (4 × SCL_HZ) = 250`. A quarter tick fires every 250 clocks (2.5 µs), and every SCL bit is made of four phases:

| Phase | Action | Why |
|---|---|---|
| ph0 | pull SCL low, put the next bit on SDA | SDA may only change while SCL is low |
| ph1 | release SCL (it rises) | |
| ph2 | wait until SCL *reads* high, then sample SDA | sampling in the middle of SCL high; waiting handles **clock stretching** |
| ph3 | pull SCL low | |

The result is SCL high for 5 µs and low for 5 µs (100 kHz). The standard-mode spec requires at least 4.0 µs high and 4.7 µs low, and the testbench checks this.

**FSM.** This is a **Moore** machine: the pin outputs depend only on state and phase. It has 8 states and a `step` counter that tracks which byte of the sequence is in progress:

| State | Does |
|---|---|
| `S_IDLE` | bus released; waits for `start` |
| `S_START` | SDA falls while SCL is high (START), then SCL goes low |
| `S_RESTART` | releases SDA, then SCL, so a new START can follow (repeated START) |
| `S_TX` | shifts out 8 bits, MSB first |
| `S_RX_ACK` | releases SDA and samples the slave's ACK. If it reads 1 (NACK): `ack_err`, then STOP |
| `S_RX` | releases SDA and shifts in 8 bits |
| `S_TX_ACK` | sends ACK after the MSB, NACK after the LSB |
| `S_STOP` | SDA low, SCL high, then SDA rises (STOP); pulses `done` |

`step` sequence: `ADDR_W → REG → ADDR_R → MSB → LSB`.

```
IDLE ─start─► START ─► TX(addr+W) ─► RX_ACK ─► TX(reg) ─► RX_ACK ─► RESTART ─► START ─►
TX(addr+R) ─► RX_ACK ─► RX(MSB) ─► TX_ACK(ACK) ─► RX(LSB) ─► TX_ACK(NACK) ─► STOP ─► IDLE
                 any RX_ACK that reads NACK ───────────────────────────────► STOP (ack_err=1)
```

### 4.2 `temp_to_bcd.v`
- Takes `T = raw[15:3]` and its sign and magnitude.
- Computes hundredths of a degree as `(|T| × 25 + 2) / 4`, because 0.0625 °C × 100 = 6.25 = 25/4. The `+2` rounds to the nearest value.
- Converts to 5 BCD digits with **double-dabble**: shift left, and add 3 to any BCD digit that is ≥ 5 before each shift. It's all combinational, with no divider.

### 4.3 `seg7_driver.v`
- The Nexys has 8 digits that share the segment lines. The driver lights one digit at a time, about 760 times per second each, which is fast enough that your eye sees all 8.
- Segments and anodes are **active low** on this board.
- Uses custom codes for blank, `-`, `C`, `°`, `E` and `r`, so it can also show `Err`.

### 4.4 `top_temp_sensor.v`
- Synchronizes the reset button.
- A timer starts a read every 25,000,000 clocks (250 ms).
- Stores the last good reading. On an ACK error, it shows `Err` and lights LED15.
- Formats the display with leading-zero blanking and puts the minus sign right before the first digit: `" 25.06°C"`, `"-10.50°C"`, `"125.75°C"`.
- LEDs: `LED[12:0]` = raw 13-bit code, `LED14` = heartbeat (toggles on every read), `LED15` = error.

---

## 5. Step 1: Simulate

### Option A: Icarus Verilog (quick, free)
```bash
cd sim
./run_sim.sh            # or:
iverilog -g2012 -o tb.out ../rtl/*.v adt7420_model.v i2c_monitor.v tb_top_temp_sensor.v && vvp tb.out
gtkwave tb_top_temp_sensor.vcd     # optional: view waveforms
```

### Option B: Vivado simulator
Add `adt7420_model.v`, `i2c_monitor.v` and `tb_top_temp_sensor.v` as **simulation sources**. Set `tb_top_temp_sensor` as the simulation top and run *Run Behavioral Simulation*. Vivado stops after 1000 ns by default, so type `run all` in the Tcl console. The results appear there.

**Readable waveform:** type `source <project>/sim/wave_setup.tcl` in the Tcl console. It restarts the simulation, builds a clean view (bus, FSM state/step, received data) and runs to 1.5 ms. Click **Zoom Fit** and you see exactly one read. Then type `run all` to finish the tests.

### Expected output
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
[no-dev]    1.095 ms  0x96  address 0x4b + WRITE  <- NACK   (lines interleaved in the real log)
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
(`o` stands for the degree sign.)

### What the testbench checks
- The value read over I2C equals the value loaded into the sensor model.
- The 7-segment digits match the expected text, including negative values and rounding.
- Each read contains exactly **2 STARTs** (START + repeated START) and **1 STOP**.
- With no device at the address, the master detects the NACK and shows `Err`.
- SCL high and low times meet the I2C standard-mode spec.
- `tri1` nets act as the pull-up resistors, just like on the board.

The testbench overrides `READ_PERIOD` to 1 ms and `REFRESH_BITS` to 6 so the simulation runs quickly. The defaults are the real hardware values.

**In the waveform viewer, look for these** (compare with the picture at the top):
SDA falling while SCL is high (START), 9 clocks per byte, SDA low on every 9th clock except the last (NACK), the Sr in the middle, and SDA rising while SCL is high at the end (STOP).

---

## 6. Step 2: Build in Vivado

1. **Create Project:** RTL Project. Choose the part from [section 1](#1-which-board-do-you-have), or pick the board under the *Boards* tab if Digilent board files are installed.
2. **Add Sources:** the 4 files in `rtl/`. Set `top_temp_sensor` as the top module.
3. **Add Constraints:** the XDC file for your board.
4. **(Optional) Add Simulation Sources:** the two files in `sim/`.
5. **Run Synthesis.** Check that there are no critical warnings about unconnected ports. Ports `TMP_SCL` and `TMP_SDA` should become `IOBUF`.
6. **Run Implementation.** Open *Report Timing Summary*: WNS must be positive. The design is small (about 400 LUTs) and meets 100 MHz easily.
7. **Open the I/O report** (*Implemented Design → Window → I/O Ports*) and confirm that every pin matches your board.
8. **Generate Bitstream.**
9. **Program the board:** *Open Hardware Manager → Open Target → Auto Connect → Program Device*.

To make the design survive power-off, generate a `.bin` file (*Settings → Bitstream → -bin_file*), then add the configuration memory device and program it. The flash part depends on the board revision; Vivado lists it.

---

## 7. Step 3: Test on the board

Expected results:
- About a quarter of a second after programming, the display shows the **room temperature**, typically around `28.xx°C`. The board itself warms the sensor a little, so the reading will be a few degrees above the air temperature.
- **Put your fingertip on the ADT7420** (a small chip labeled "TEMP" near the display, depending on board revision). The value rises over a few seconds. Remove your finger and it falls back. This is your proof for "validated through hardware testing".
- **LED14** blinks at about 2 Hz: reads are completing.
- **LED[12:0]** shows the raw code changing.
- Pressing **CPU_RESET** (the red button) briefly shows `0.00°C` until the next read.

Take a photo or short video of the display changing when you touch the sensor, and capture an ILA screenshot (section 8). Both are useful evidence for interviews and your GitHub README.

### Troubleshooting

| Symptom | Likely cause |
|---|---|
| `Err` shown, LED15 on | Wrong XDC for your board version, wrong sensor pins, or wrong address. Check [section 1](#1-which-board-do-you-have). |
| Stuck at `0.00°C`, LED14 not blinking | Clock or reset pin wrong; reset held. Check E3 and C12. |
| Garbage or mirrored digits | Segment or anode pin order wrong in the XDC. |
| Digits dim or flickering | Change `REFRESH_BITS` (the default of 20 is right for 100 MHz). |
| Reading frozen | Bus stuck low. Press reset; check that you didn't drive '1' on SDA in your own edits. |

---

## 8. Debugging with the ILA

Use the ILA (Integrated Logic Analyzer) to capture the real bus inside the FPGA:

1. After synthesis: *Open Synthesized Design → Set Up Debug*.
2. Add these nets: `u_i2c/scl_in`, `u_i2c/sda_in`, `u_i2c/state`, `u_i2c/step`, `u_i2c/ack_err`, `u_i2c/rdata`.
   (Or add `(* mark_debug = "true" *)` before those `reg`/`wire` declarations.)
3. Use sample depth 4096 with the 100 MHz clock. One read takes about 490 µs, or 49,000 samples. To see a whole read, either sample the nets every quarter tick, or trigger on `state == S_RX` to capture the data bytes.
4. Trigger on `state` leaving `S_IDLE`. Compare the result with the simulation waveform. They should match.

---

## 9. Extensions
- **16-bit resolution:** at startup, write `0x80` to the configuration register `0x03`. Then T = `raw` (no shift) and 1 LSB = 0.0078 °C. This needs a write transaction, so add a `rw` input and a write path to the master.
- **Read the ID register** (`0x0B`, should return `0xCB`) as a power-on self-test.
- **°F display:** select it with SW0. °F = °C × 9/5 + 32.
- **UART output** to a PC terminal and logging.
- **Over-temperature alarm:** program T_HIGH (registers `0x04`/`0x05`) and use the `TMP_INT` pin.
- Make the master generic: N-byte reads and writes, and 400 kHz fast mode (`SCL_HZ = 400_000`).

---

## 10. Interview questions you should be able to answer

**Why must SDA and SCL be open-drain?** Several devices share the wires. If one drove 1 while another drove 0, that would be a short circuit. With open-drain, any device can pull low safely, and the pull-up resistor provides the high level. This is also what makes ACK, clock stretching and arbitration possible.

**What is a repeated START, and why do you need it here?** It's a START with no STOP before it. The master writes the register pointer, then turns the bus around to read without giving it up. If you sent STOP and then START instead, the ADT7420 would still work, but other devices or a multi-master bus might not.

**Why does the master NACK the last byte?** It tells the slave to stop sending and release SDA, so that the master can generate the STOP condition.

**How do you get 100 kHz from 100 MHz?** A counter makes a tick every 250 clocks (a quarter of the SCL period). Four ticks make one SCL period, so 100 MHz / (4 × 250) = 100 kHz. Using a tick instead of a divided clock keeps the whole design in one clock domain.

**Why are SDA and SCL synchronized?** They're asynchronous inputs. Two flip-flops reduce the risk of metastability before the FSM uses them.

**How do you convert the raw value to °C?** In 13-bit mode, shift right by 3. The result is two's complement with 1 LSB = 1/16 °C. For display: hundredths = |T| × 25 / 4, then binary-to-BCD with double-dabble.

**Moore or Mealy?** Moore. The pin outputs depend only on state and phase; inputs (ACK bit, `start`) only affect transitions.

**How did you verify it?** In simulation, a self-checking testbench with a behavioral ADT7420 model covers positive, negative and zero temperatures, the NACK case, transaction structure and SCL timing. In hardware, the display tracked a fingertip on the sensor, and the ILA captured the real bus.

**What happens if the slave holds SCL low?** In ph2 the master waits until SCL actually reads high. That's clock stretching.
