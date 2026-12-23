# runs every testbench in xsim from a terminal, no project needed.
#   cd vivado/build_sim  (any scratch dir)  then
#   vivado -mode batch -source ../run_all_tbs.tcl
# or just: xvlog/xelab/xsim by hand, each tb header has the commands.
#
# prints one PASS/FAIL line per tb at the end.

set repo [file normalize [file join [file dirname [info script]] ..]]
set dir  [file join $repo vivado sim]
file mkdir $dir
cd $dir
foreach f [concat [glob [file join $repo vectors *.txt]] [glob [file join $repo rtl *.mem]]] {
    file copy -force $f $dir
}

set rtl [concat [glob [file join $repo rtl *.sv]] [glob [file join $repo rtl uart *.sv]]]
set results {}
foreach tb {tb_nco_mixer tb_cic_decim tb_comp_fir tb_fm_demod tb_ddc_core tb_tone_source
            tb_async_fifo tb_cfg_cdc tb_ddc_regs tb_xadc_source tb_uart_axil_bridge tb_ddc_uart_top} {
    exec xvlog -sv {*}$rtl [file join $repo tb axis_check.sv] [file join $repo tb fake_xadc.sv] [file join $repo tb $tb.sv] >@ stdout
    exec xelab $tb -s ${tb}_sim -timescale 1ns/1ps >@ stdout
    set log [exec xsim ${tb}_sim -R]
    if {![regexp {FAIL} $log] && [regexp {PASS tb_\w+[^\n]*} $log line]} {
        lappend results $line
    } else {
        lappend results "FAIL $tb (see [file join $dir xsim.log])"
    }
}
puts "----"
foreach r $results { puts $r }
puts "----"
