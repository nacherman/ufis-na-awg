# sim_phase02.tcl
# Written by Nils_Achermann
# Runs Phase 02 DAC LVDS simulation in Vivado batch mode

set proj_dir [pwd]
set rtl_dir  "$proj_dir/reference_hdl/rtl"
set sim_dir  "$proj_dir/reference_hdl/sim"

# Open the existing project
open_project "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"

# Remove old simulation files if present
remove_files -quiet [get_files -quiet -of_objects [get_filesets sim_1] \
    -filter {NAME =~ *dac_lvds*}]
remove_files -quiet [get_files -quiet -of_objects [get_filesets sim_1] \
    -filter {NAME =~ *tb_phase02*}]

# Remove old RTL from sources if present
remove_files -quiet [get_files -quiet -of_objects [get_filesets sources_1] \
    -filter {NAME =~ *dac_lvds_output*}]

# Add RTL source
add_files -norecurse "$rtl_dir/dac_lvds_output.v"
set_property top dac_lvds_output [get_filesets sources_1]

# Add simulation testbench
add_files -fileset sim_1 -norecurse "$sim_dir/tb_phase02_dac_lvds.v"
set_property top tb_phase02_dac_lvds [get_filesets sim_1]
set_property top_lib {} [get_filesets sim_1]

# Compile and run simulation
launch_simulation -simset sim_1 -mode behavioral

# Run until finish
run -all

# Close
close_sim
close_project

puts "=== Phase 02 simulation complete ==="
