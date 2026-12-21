# creates the vivado project - sims, synthesis, bitstream, all from the gui.
# only needs to run once - after that just open vivado/ddc/ddc.xpr.
#
# from the vivado tcl console (or Tools > Run Tcl Script):
#   source path/to/vivado/create_project.tcl
# or from a terminal:
#   vivado -mode batch -source vivado/create_project.tcl
#
# part is the basys 3 artix-7 (xc7a35tcpg236-1)

set repo [file normalize [file join [file dirname [info script]] ..]]

create_project ddc [file join $repo vivado ddc] -part xc7a35tcpg236-1 -force

# rtl + the two rom images ($readmemh finds them by bare filename)
add_files [glob [file join $repo rtl *.sv] [file join $repo rtl uart *.sv]]
add_files [glob [file join $repo rtl *.mem]]

# testbenches + vector files. vivado copies the txt/mem files into the sim
# working dir so the tbs find them by bare filename too
add_files -fileset sim_1 [glob [file join $repo tb *.sv]]
add_files -fileset sim_1 [glob [file join $repo vectors *.txt]]
# (the .mem files are already in sources_1, which sims use too - adding
# them to sim_1 again just makes vivado complain they're already in)

# [list ...] because of the space in the repo path, same trap as the aes repo
add_files -fileset constrs_1 [list [file join $repo constraints basys3.xdc]]
set_property top ddc_uart_top [current_fileset]

# same impl steps as build_bitstream.tcl
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]

# default sim is the whole chain against the model. right click any other tb
# under Simulation Sources -> Set as Top to run it, they're all self checking
set_property top tb_ddc_core [get_filesets sim_1]
set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]

puts "done. open [file join $repo vivado ddc ddc.xpr] and hit Run Simulation."
