#============================================================================
# Project:  UFIS_NA AWG System
# File:     sim_phase03.tcl
# Author:   Nils_Achermann
# Date:     2026-03-17
# Version:  1.0
#
# Description:
#   Vivado batch-mode simulation script for Phase 03 — SPI Master.
#   Compiles spi_master.v and tb_phase03_spi_master.v, runs behavioral
#   simulation, captures results to sim_phase03.log.
#
# License:  Proprietary — All rights reserved
#============================================================================

set proj_dir [pwd]
set rtl_dir  "$proj_dir/reference_hdl/rtl"
set sim_dir  "$proj_dir/reference_hdl/sim"

# Open the existing Vivado project
open_project "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"

# Remove old Phase 03 files if present
remove_files -quiet [get_files -quiet -of_objects [get_filesets sim_1] \
    -filter {NAME =~ *spi_master*}]
remove_files -quiet [get_files -quiet -of_objects [get_filesets sim_1] \
    -filter {NAME =~ *tb_phase03*}]
remove_files -quiet [get_files -quiet -of_objects [get_filesets sources_1] \
    -filter {NAME =~ *spi_master*}]

# Add RTL source
add_files -norecurse "$rtl_dir/spi_master.v"
set_property top spi_master [get_filesets sources_1]

# Add simulation testbench
add_files -fileset sim_1 -norecurse "$sim_dir/tb_phase03_spi_master.v"
set_property top tb_phase03_spi_master [get_filesets sim_1]
set_property top_lib {} [get_filesets sim_1]

# Compile and run simulation
launch_simulation -simset sim_1 -mode behavioral

# Run until $finish
run -all

close_sim
close_project

puts "=== Phase 03 SPI Master simulation complete ==="
