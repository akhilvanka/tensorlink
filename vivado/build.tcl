set root [file normalize [file dirname [info script]]/..]
set out  $root/vivado/out
file mkdir $out

read_verilog -sv [glob $root/rtl/*.sv]
read_xdc $root/constraints/nexys_a7.xdc

synth_design -top nexys_a7_top -part xc7a100tcsg324-1
opt_design
place_design
route_design

report_timing_summary -file $out/timing.rpt
report_utilization    -file $out/util.rpt

write_bitstream -force $out/tensorlink.bit
puts "bitstream: $out/tensorlink.bit"
