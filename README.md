# I2C-Based Temperature Sensor Interface on Nexys-4 FPGA

This project reads the temperature from the **ADT7420 sensor** on the Nexys-4 FPGA board using the **I2C protocol**, and shows it on the board's 7-segment display, for example `25.06°C`.

The I2C master is written in **Verilog**, then simulated, built and tested in **Xilinx Vivado**.

---

## What it does
- Reads the temperature every 250 ms
- Shows it on the 7-segment display, with 2 decimal places
- Shows `Err` if the sensor does not respond
- LEDs show the raw reading and a blink on every read

---

## How I2C works here
I2C uses just two wires:
- **SCL**: the clock, controlled by the FPGA (master)
- **SDA**: the data line, shared by the FPGA and the sensor

To read the temperature, the FPGA:
1. sends a **START**
2. sends the sensor's address (`0x4B`) and says "write"
3. tells the sensor which register it wants (`0x00` = temperature)
4. sends a **repeated START** and the address again, now saying "read"
5. reads 2 bytes of temperature data from the sensor
6. sends a **STOP**

After every byte, the receiver answers with an **ACK** ("got it"). After the last byte, the FPGA sends a **NACK** ("that's enough") before stopping.

![I2C protocol diagram](docs/i2c_protocol_diagram.png)

**Converting the reading:** the sensor sends `0x0C88`. Dropping the last 3 bits gives 401, and each step is 0.0625 °C, so 401 × 0.0625 = **25.06 °C**.

---

## Design files

| File | What it does |
|---|---|
| `rtl/i2c_master.v` | The I2C master: generates START/STOP, sends the address, reads the data, handles ACK/NACK |
| `rtl/temp_to_bcd.v` | Converts the sensor reading into decimal digits |
| `rtl/seg7_driver.v` | Drives the 8-digit 7-segment display |
| `rtl/top_temp_sensor.v` | Top module: connects everything together |
| `sim/tb_top_temp_sensor.v` | Testbench |
| `sim/adt7420_model.v` | A model of the sensor, used only in simulation |
| `sim/i2c_monitor.v` | Prints the I2C traffic as text during simulation |
| `constraints/nexys4_ddr_nexys_a7.xdc` | Pin assignments for the board |

### I2C master state machine
| State | What happens |
|---|---|
| IDLE | waits for the next read |
| START | starts communication |
| TX | sends a byte (address or register number) |
| RX_ACK | checks the sensor's ACK |
| RESTART | repeated START before reading |
| RX | receives a data byte |
| TX_ACK | sends ACK (first byte) or NACK (last byte) |
| STOP | ends communication |

---

## Simulation (Vivado)

The testbench connects the design to a model of the sensor and checks the results automatically:
- reads several temperatures (25.06, −10.50, 125.75, 0.00 and −0.06 °C) and checks the display output
- checks that a missing sensor is detected (NACK) and `Err` is shown
- checks that the I2C clock timing meets the standard (100 kHz)

### Result
```
[sensor]    1.005 ms  START
[sensor]    1.095 ms  0x96  address 0x4b + WRITE  <-  ACK
[sensor]    1.185 ms  0x00  register pointer       <-  ACK
[sensor]    1.203 ms  REPEATED START (Sr)
[sensor]    1.293 ms  0x97  address 0x4b + READ   <-  ACK
[sensor]    1.383 ms  0x0c  data MSB from sensor  -> master  ACK
[sensor]    1.473 ms  0x88  data LSB from sensor  -> master NACK
[sensor]    1.488 ms  STOP

PASS 25.0625C   raw=0x0c88  display='  25.06oC'
PASS -10.5C     raw=0xfac0  display=' -10.50oC'
PASS 125.75C    raw=0x3ee0  display=' 125.75oC'
PASS 0C         raw=0x0000  display='   0.00oC'
PASS -0.0625C   raw=0xfff8  display='  -0.06oC'
PASS NACK test: no device -> ack_err=1, display='   Err   '

*** ALL TESTS PASSED ***
```

### Waveform: one complete read
![Full read in Vivado](docs/vivado_full_read.png)

The FSM goes through all its states, and `rdata` ends at **0C88**, which is 25.06 °C.

### Waveform: START and address byte (zoomed in)
![START and address byte](docs/vivado_start_address_byte.png)

SDA falls while SCL is high: that's the **START**. Then the address byte `0x96` is sent one bit at a time.

### How to run the simulation
1. Add the `rtl` files as design sources and the `sim` files as simulation sources.
2. Click **Run Behavioral Simulation**.
3. In the Tcl console, run `source sim/wave_setup.tcl` for a clean waveform view, then `run all`.

---

## FPGA implementation

| | |
|---|---|
| Board | Digilent Nexys-4 DDR / Nexys A7 |
| FPGA | Artix-7 (`xc7a100tcsg324-1`) |
| Sensor | ADT7420 (on board), I2C address `0x4B` |
| Clock | 100 MHz |

### Steps in Vivado
1. Add the `rtl` files and the XDC constraints file.
2. Run Synthesis → Implementation → Generate Bitstream.
3. Program the board from the Hardware Manager.

### Expected behavior on board
- The display shows the room temperature.
- Touching the sensor makes the reading go up.
- `CPU_RESET` resets the design.

---

## Tools
- **Verilog**
- **Xilinx Vivado** (simulation, synthesis, implementation, programming)
