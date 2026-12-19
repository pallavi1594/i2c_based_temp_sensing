#!/bin/sh
# Run the self-checking testbench with Icarus Verilog (run from the sim/ folder).
set -e
iverilog -g2012 -Wall -o tb.out ../rtl/*.v adt7420_model.v i2c_monitor.v tb_top_temp_sensor.v
vvp -n tb.out
