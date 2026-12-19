# =====================================================================
# wave_setup.tcl  --  clean waveform view of ONE I2C read (Vivado xsim)
#
# Use (after "Run Behavioral Simulation" has opened):
#   In the Tcl Console:   source <path-to-project>/sim/wave_setup.tcl
#   Then click "Zoom Fit" in the waveform toolbar.
#
# The first read happens at about 1.0 - 1.49 ms, so the script simulates
# only up to 1.5 ms. Type "run all" afterwards to finish the full test.
#
# state:  0 IDLE  1 START  2 RESTART  3 TX  4 RX_ACK  5 RX  6 TX_ACK  7 STOP
# step :  0 addr+W   1 register ptr   2 addr+R   3 MSB   4 LSB
# =====================================================================
set tb  /tb_top_temp_sensor
set m   $tb/dut/u_i2c

restart
create_wave_config i2c_read_view

add_wave_divider "I2C BUS"
add_wave $tb/scl
add_wave $tb/sda

add_wave_divider "MASTER FSM"
add_wave -radix unsigned $m/state
add_wave -radix unsigned $m/step
add_wave -radix unsigned $m/bitcnt
add_wave -radix hex      $m/shreg
add_wave                 $m/ack_err
add_wave                 $m/done

add_wave_divider "RESULT"
add_wave -radix hex      $m/rdata
add_wave -radix hex      $tb/dut/temp_raw

run 1.5ms
