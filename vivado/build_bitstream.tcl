# non project build, synth -> bitstream, reports in vivado/build.
#   vivado -mode batch -source vivado/build_bitstream.tcl

set repo  [file normalize [file join [file dirname [info script]] ..]]
set build [file join $repo vivado build]
set part  xc7a35tcpg236-1
set top   ddc_uart_top

file mkdir $build
cd $build

# the .mem files have to be in the dir synthesis runs from for $readmemh
foreach f [glob [file join $repo rtl *.mem]] { file copy -force $f $build }

read_verilog -sv [glob [file join $repo rtl *.sv] [file join $repo rtl uart *.sv]]
read_xdc [list [file join $repo constraints basys3.xdc]]

synth_design -top $top -part $part
write_checkpoint -force [file join $build post_synth.dcp]
report_utilization -file [file join $build post_synth_util.rpt]

opt_design
place_design
phys_opt_design
route_design

write_checkpoint -force [file join $build post_route.dcp]
report_utilization      -file [file join $build post_route_util.rpt]
report_utilization -hierarchical -file [file join $build post_route_util_hier.rpt]
report_timing_summary   -file [file join $build post_route_timing.rpt]
report_timing -sort_by group -max_paths 10 -path_type full_clock_expanded \
              -file [file join $build post_route_paths.rpt]
# every path between the two clocks, and whether vivado sees a safe crossing
report_cdc -details     -file [file join $build post_route_cdc.rpt]
report_drc              -file [file join $build post_route_drc.rpt]

write_bitstream -force [file join $build $top.bit]

set wns [get_property SLACK [get_timing_paths -delay_type max]]
set whs [get_property SLACK [get_timing_paths -delay_type min]]
puts "----"
puts "bitstream: [file join $build $top.bit]"
puts "WNS $wns ns   WHS $whs ns"
if {$wns < 0 || $whs < 0} {
    puts "TIMING NOT MET - do not trust the board until this is fixed"
} else {
    puts "timing met"
}
puts "----"
