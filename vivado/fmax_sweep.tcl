# how fast can the ddc itself go. builds only ddc_core (no uart, no registers,
# no MMCM - its limits get in the way over about 130 MHz) at one clock period
# and prints the slack after routing. walk the period down until it fails.
# same idea as the sweep in my aes repo.
#
# from the repo root, one period at a time:
#   vivado -mode batch -source vivado/fmax_sweep.tcl -tclargs 7.0
#
# period - WNS from a run that FAILS is the honest number. once a run meets
# timing vivado stops trying, so its slack doesn't mean much. it only counts
# paths from register to register, not the ones to the ports, because in the
# real design those ports are wires to something else inside the chip.

if {[llength $argv] != 1} {
    puts "usage: vivado -mode batch -source vivado/fmax_sweep.tcl -tclargs <period_ns>"
    exit 1
}
set period [lindex $argv 0]

set repo  [file normalize [file join [file dirname [info script]] ..]]
set build [file join $repo vivado build fmax_$period]
file mkdir $build
cd $build
foreach f [glob [file join $repo rtl *.mem]] { file copy -force $f $build }

read_verilog -sv [glob [file join $repo rtl *.sv]]
set xdc [file join $build clock.xdc]
set f [open $xdc w]
puts $f "create_clock -period $period -name clk \[get_ports clk\]"
close $f
read_xdc [list $xdc]

# out of context = just this block, no pins
synth_design -mode out_of_context -top ddc_core -part xc7a35tcpg236-1
opt_design
place_design
phys_opt_design
route_design

report_timing -max_paths 5 -file [file join $build paths.rpt]
report_utilization -file [file join $build util.rpt]
set wns [get_property SLACK [get_timing_paths -delay_type max]]
puts "----"
puts "FMAX SWEEP  ddc_core  period $period ns  WNS $wns  path [format %.3f [expr {$period - $wns}]] ns = [format %.1f [expr {1000.0 / ($period - $wns)}]] MHz"
puts "----"
