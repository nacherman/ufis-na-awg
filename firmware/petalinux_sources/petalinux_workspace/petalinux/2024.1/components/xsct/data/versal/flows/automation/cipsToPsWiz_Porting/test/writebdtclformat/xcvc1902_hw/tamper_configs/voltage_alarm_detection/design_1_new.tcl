
################################################################
# This is a generated script based on design: design_1
#
# Though there are limitations about the generated script,
# the main purpose of this utility is to make learning
# IP Integrator Tcl commands easier.
################################################################

namespace eval _tcl {
proc get_script_folder {} {
   set script_path [file normalize [info script]]
   set script_folder [file dirname $script_path]
   return $script_folder
}
}
variable script_folder
set script_folder [_tcl::get_script_folder]

################################################################
# Check if script is running in correct Vivado version.
################################################################
set scripts_vivado_version 2023.1
set current_vivado_version [version -short]

if { [string first $scripts_vivado_version $current_vivado_version] == -1 } {
   puts ""
   catch {common::send_gid_msg -ssname BD::TCL -id 2041 -severity "ERROR" "This script was generated using Vivado <$scripts_vivado_version> and is being run in <$current_vivado_version> of Vivado. Please run the script in Vivado <$scripts_vivado_version> then open the design in Vivado <$current_vivado_version>. Upgrade the design by running \"Tools => Report => Report IP Status...\", then run write_bd_tcl to create an updated script."}

   return 1
}

################################################################
# START
################################################################

# To test this script, run the following commands from Vivado Tcl console:
# source design_1_script.tcl

# If there is no project opened, this script will create a
# project, but make sure you do not have an existing project
# <./myproj/project_1.xpr> in the current working folder.

set list_projs [get_projects -quiet]
if { $list_projs eq "" } {
   create_project project_1 myproj -part xcvc1902-vsva2197-1LP-e-S
}


# CHANGE DESIGN NAME HERE
variable design_name
set design_name design_1

# If you do not already have an existing IP Integrator design open,
# you can create a design using the following command:
#    create_bd_design $design_name

# Creating design if needed
set errMsg ""
set nRet 0

set cur_design [current_bd_design -quiet]
set list_cells [get_bd_cells -quiet]

if { ${design_name} eq "" } {
   # USE CASES:
   #    1) Design_name not set

   set errMsg "Please set the variable <design_name> to a non-empty value."
   set nRet 1

} elseif { ${cur_design} ne "" && ${list_cells} eq "" } {
   # USE CASES:
   #    2): Current design opened AND is empty AND names same.
   #    3): Current design opened AND is empty AND names diff; design_name NOT in project.
   #    4): Current design opened AND is empty AND names diff; design_name exists in project.

   if { $cur_design ne $design_name } {
      common::send_gid_msg -ssname BD::TCL -id 2001 -severity "INFO" "Changing value of <design_name> from <$design_name> to <$cur_design> since current design is empty."
      set design_name [get_property NAME $cur_design]
   }
   common::send_gid_msg -ssname BD::TCL -id 2002 -severity "INFO" "Constructing design in IPI design <$cur_design>..."

} elseif { ${cur_design} ne "" && $list_cells ne "" && $cur_design eq $design_name } {
   # USE CASES:
   #    5) Current design opened AND has components AND same names.

   set errMsg "Design <$design_name> already exists in your project, please set the variable <design_name> to another value."
   set nRet 1
} elseif { [get_files -quiet ${design_name}.bd] ne "" } {
   # USE CASES: 
   #    6) Current opened design, has components, but diff names, design_name exists in project.
   #    7) No opened design, design_name exists in project.

   set errMsg "Design <$design_name> already exists in your project, please set the variable <design_name> to another value."
   set nRet 2

} else {
   # USE CASES:
   #    8) No opened design, design_name not in project.
   #    9) Current opened design, has components, but diff names, design_name not in project.

   common::send_gid_msg -ssname BD::TCL -id 2003 -severity "INFO" "Currently there is no design <$design_name> in project, so creating one..."

   create_bd_design $design_name

   common::send_gid_msg -ssname BD::TCL -id 2004 -severity "INFO" "Making design <$design_name> as current_bd_design."
   current_bd_design $design_name

}

common::send_gid_msg -ssname BD::TCL -id 2005 -severity "INFO" "Currently the variable <design_name> is equal to \"$design_name\"."

if { $nRet != 0 } {
   catch {common::send_gid_msg -ssname BD::TCL -id 2006 -severity "ERROR" $errMsg}
   return $nRet
}

set bCheckIPsPassed 1
##################################################################
# CHECK IPs
##################################################################
set bCheckIPs 1
if { $bCheckIPs == 1 } {
   set list_check_ips "\ 
xilinx.com:ip:axi_bram_ctrl:4.1\
xilinx.com:ip:emb_mem_gen:1.0\
xilinx.com:ip:axi_traffic_gen:3.0\
xilinx.com:ip:proc_sys_reset:5.0\
xilinx.com:ip:versal_cips:3.3\
"

   set list_ips_missing ""
   common::send_gid_msg -ssname BD::TCL -id 2011 -severity "INFO" "Checking if the following IPs exist in the project's IP catalog: $list_check_ips ."

   foreach ip_vlnv $list_check_ips {
      set ip_obj [get_ipdefs -all $ip_vlnv]
      if { $ip_obj eq "" } {
         lappend list_ips_missing $ip_vlnv
      }
   }

   if { $list_ips_missing ne "" } {
      catch {common::send_gid_msg -ssname BD::TCL -id 2012 -severity "ERROR" "The following IPs are not found in the IP Catalog:\n  $list_ips_missing\n\nResolution: Please add the repository containing the IP(s) to the project." }
      set bCheckIPsPassed 0
   }

}

if { $bCheckIPsPassed != 1 } {
  common::send_gid_msg -ssname BD::TCL -id 2023 -severity "WARNING" "Will not continue with creation of design due to the error(s) above."
  return 3
}

##################################################################
# DESIGN PROCs
##################################################################



# Procedure to create entire design; Provide argument to make
# procedure reusable. If parentCell is "", will use root.
proc create_root_design { parentCell } {

  variable script_folder
  variable design_name

  if { $parentCell eq "" } {
     set parentCell [get_bd_cells /]
  }

  # Get object for parentCell
  set parentObj [get_bd_cells $parentCell]
  if { $parentObj == "" } {
     catch {common::send_gid_msg -ssname BD::TCL -id 2090 -severity "ERROR" "Unable to find parent cell <$parentCell>!"}
     return
  }

  # Make sure parentObj is hier blk
  set parentType [get_property TYPE $parentObj]
  if { $parentType ne "hier" } {
     catch {common::send_gid_msg -ssname BD::TCL -id 2091 -severity "ERROR" "Parent <$parentObj> has TYPE = <$parentType>. Expected to be <hier>."}
     return
  }

  # Save current instance; Restore later
  set oldCurInst [current_bd_instance .]

  # Set parent object as current
  current_bd_instance $parentObj


  # Create interface ports

  # Create ports

  # Create instance: axi_bram_ctrl_0, and set properties
  set axi_bram_ctrl_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_bram_ctrl:4.1 axi_bram_ctrl_0 ]
  set_property CONFIG.DATA_WIDTH {128} $axi_bram_ctrl_0


  # Create instance: axi_bram_ctrl_0_bram, and set properties
  set axi_bram_ctrl_0_bram [ create_bd_cell -type ip -vlnv xilinx.com:ip:emb_mem_gen:1.0 axi_bram_ctrl_0_bram ]
  set_property CONFIG.MEMORY_TYPE {True_Dual_Port_RAM} $axi_bram_ctrl_0_bram


  # Create instance: axi_traffic_gen_0, and set properties
  set axi_traffic_gen_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_traffic_gen:3.0 axi_traffic_gen_0 ]
  set_property -dict [list \
    CONFIG.ATG_OPTIONS {High Level Traffic} \
    CONFIG.DATA_SIZE_AVG {16} \
    CONFIG.MASTER_AXI_WIDTH {128} \
  ] $axi_traffic_gen_0


  # Create instance: axi_traffic_gen_1, and set properties
  set axi_traffic_gen_1 [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_traffic_gen:3.0 axi_traffic_gen_1 ]
  set_property -dict [list \
    CONFIG.ATG_OPTIONS {High Level Traffic} \
    CONFIG.DATA_SIZE_AVG {16} \
    CONFIG.MASTER_AXI_WIDTH {128} \
  ] $axi_traffic_gen_1


  # Create instance: axi_traffic_gen_2, and set properties
  set axi_traffic_gen_2 [ create_bd_cell -type ip -vlnv xilinx.com:ip:axi_traffic_gen:3.0 axi_traffic_gen_2 ]
  set_property -dict [list \
    CONFIG.ATG_OPTIONS {High Level Traffic} \
    CONFIG.DATA_SIZE_AVG {16} \
    CONFIG.MASTER_AXI_WIDTH {128} \
  ] $axi_traffic_gen_2


  # Create instance: rst_versal_cips_0_100M, and set properties
  set rst_versal_cips_0_100M [ create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_versal_cips_0_100M ]

  # Create instance: versal_cips_0, and set properties
  set versal_cips_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:versal_cips:3.3 versal_cips_0 ]
  set_property -dict [list \
    CONFIG.CLOCK_MODE {Custom} \
    CONFIG.DEVICE_INTEGRITY_MODE {Custom} \
    CONFIG.PS_PL_CONNECTIVITY_MODE {Custom} \
    CONFIG.PS_PMC_CONFIG { \
      CLOCK_MODE {Custom} \
      DEVICE_INTEGRITY_MODE {Custom} \
      PMC_EXTERNAL_TAMPER {{ENABLE 0} {IO NONE}} \
      PMC_TAMPER_EXTMIO_ENABLE {0} \
      PMC_TAMPER_EXTMIO_ERASE_BBRAM {0} \
      PMC_TAMPER_GLITCHDETECT_ENABLE {0} \
      PMC_TAMPER_GLITCHDETECT_ERASE_BBRAM {0} \
      PMC_TAMPER_JTAGDETECT_ENABLE {0} \
      PMC_TAMPER_JTAGDETECT_ERASE_BBRAM {0} \
      PMC_TAMPER_SUP_0_31_ENABLE {1} \
      PMC_TAMPER_SUP_0_31_ERASE_BBRAM {0} \
      PMC_TAMPER_SUP_0_31_RESPONSE {SYS INTERRUPT} \
      PMC_TAMPER_TEMPERATURE_ENABLE {0} \
      PMC_TAMPER_TEMPERATURE_ERASE_BBRAM {0} \
      PS_GEN_IPI0_ENABLE {1} \
      PS_GEN_IPI1_ENABLE {1} \
      PS_GEN_IPI1_MASTER {R5_0} \
      PS_GEN_IPI2_ENABLE {1} \
      PS_GEN_IPI2_MASTER {R5_1} \
      PS_GEN_IPI3_ENABLE {1} \
      PS_GEN_IPI3_MASTER {S_AXI_GP0} \
      PS_GEN_IPI4_ENABLE {1} \
      PS_GEN_IPI4_MASTER {A72} \
      PS_GEN_IPI5_ENABLE {1} \
      PS_GEN_IPI5_MASTER {S_AXI_GP2} \
      PS_GEN_IPI6_ENABLE {1} \
      PS_GEN_IPI6_MASTER {S_AXI_GP4} \
      PS_I2CSYSMON_PERIPHERAL {{ENABLE 0} {IO {PS_MIO 23 .. 24}}} \
      PS_NUM_FABRIC_RESETS {1} \
      PS_PL_CONNECTIVITY_MODE {Custom} \
      PS_UART0_PERIPHERAL {{ENABLE 1} {IO {PMC_MIO 42 .. 43}}} \
      PS_USE_M_AXI_FPD {1} \
      PS_USE_PMCPL_CLK0 {1} \
      PS_USE_S_AXI_FPD {1} \
      PS_USE_S_AXI_GP2 {1} \
      PS_USE_S_AXI_LPD {1} \
      SMON_ALARMS {Set_Alarms_On} \
      SMON_ENABLE_TEMP_AVERAGING {0} \
      SMON_INTERFACE_TO_USE {None} \
      SMON_MEAS11 {{ALARM_ENABLE 0} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 0} {MODE {2 V unipolar}} {NAME GTY_AVCC_103} {SUPPLY_NUM 0}} \
      SMON_MEAS35 {{ALARM_ENABLE 1} {ALARM_LOWER 0} {ALARM_UPPER 2} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCCAUX_SMON} {SUPPLY_NUM 20}} \
      SMON_MEAS36 {{ALARM_ENABLE 0} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 0} {MODE {2 V unipolar}} {NAME VCCINT} {SUPPLY_NUM 0}} \
      SMON_MEAS40 {{ALARM_ENABLE 0} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 0} {MODE {4 V unipolar}} {NAME VCCO_501} {SUPPLY_NUM 0}} \
      SMON_MEAS55 {{ALARM_ENABLE 0} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 0} {MODE {2 V unipolar}} {NAME VCC_BATT} {SUPPLY_NUM 0}} \
      SMON_TEMP_AVERAGING_SAMPLES {0} \
    } \
    CONFIG.PS_PMC_CONFIG_APPLIED {1} \
  ] $versal_cips_0


  # Create interface connections
  connect_bd_intf_net -intf_net axi_bram_ctrl_0_BRAM_PORTA [get_bd_intf_pins axi_bram_ctrl_0/BRAM_PORTA] [get_bd_intf_pins axi_bram_ctrl_0_bram/BRAM_PORTA]
  connect_bd_intf_net -intf_net axi_bram_ctrl_0_BRAM_PORTB [get_bd_intf_pins axi_bram_ctrl_0/BRAM_PORTB] [get_bd_intf_pins axi_bram_ctrl_0_bram/BRAM_PORTB]
  connect_bd_intf_net -intf_net axi_traffic_gen_0_M_AXI [get_bd_intf_pins axi_traffic_gen_0/M_AXI] [get_bd_intf_pins versal_cips_0/S_AXI_FPD]
  connect_bd_intf_net -intf_net axi_traffic_gen_1_M_AXI [get_bd_intf_pins axi_traffic_gen_1/M_AXI] [get_bd_intf_pins versal_cips_0/S_AXI_LPD]
  connect_bd_intf_net -intf_net axi_traffic_gen_2_M_AXI [get_bd_intf_pins axi_traffic_gen_2/M_AXI] [get_bd_intf_pins versal_cips_0/S_AXI_GP2]
  connect_bd_intf_net -intf_net versal_cips_0_M_AXI_FPD [get_bd_intf_pins axi_bram_ctrl_0/S_AXI] [get_bd_intf_pins versal_cips_0/M_AXI_FPD]

  # Create port connections
  connect_bd_net -net clk_wizard_0_clk_out1 [get_bd_pins axi_bram_ctrl_0/s_axi_aclk] [get_bd_pins axi_traffic_gen_0/s_axi_aclk] [get_bd_pins axi_traffic_gen_1/s_axi_aclk] [get_bd_pins axi_traffic_gen_2/s_axi_aclk] [get_bd_pins rst_versal_cips_0_100M/slowest_sync_clk] [get_bd_pins versal_cips_0/m_axi_fpd_aclk] [get_bd_pins versal_cips_0/pl0_ref_clk] [get_bd_pins versal_cips_0/s_axi_fpd_aclk] [get_bd_pins versal_cips_0/s_axi_gp2_aclk] [get_bd_pins versal_cips_0/s_axi_lpd_aclk]
  connect_bd_net -net rst_versal_cips_0_100M_peripheral_aresetn [get_bd_pins axi_bram_ctrl_0/s_axi_aresetn] [get_bd_pins axi_traffic_gen_0/s_axi_aresetn] [get_bd_pins axi_traffic_gen_1/s_axi_aresetn] [get_bd_pins axi_traffic_gen_2/s_axi_aresetn] [get_bd_pins rst_versal_cips_0_100M/peripheral_aresetn]
  connect_bd_net -net versal_cips_0_pl0_resetn [get_bd_pins rst_versal_cips_0_100M/ext_reset_in] [get_bd_pins versal_cips_0/pl0_resetn]

  # Create address segments
  assign_bd_address -offset 0xFFA80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_0] -force
  assign_bd_address -offset 0xFFA90000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_1] -force
  assign_bd_address -offset 0xFFAA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_2] -force
  assign_bd_address -offset 0xFFAB0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_3] -force
  assign_bd_address -offset 0xFFAC0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_4] -force
  assign_bd_address -offset 0xFFAD0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_5] -force
  assign_bd_address -offset 0xFFAE0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_6] -force
  assign_bd_address -offset 0xFFAF0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_adma_7] -force
  assign_bd_address -offset 0xFD5C0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_apu_0] -force
  assign_bd_address -offset 0xF0800000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_0] -force
  assign_bd_address -offset 0xF0D10000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a720_cti] -force
  assign_bd_address -offset 0xF0D00000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a720_dbg] -force
  assign_bd_address -offset 0xF0D30000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a720_etm] -force
  assign_bd_address -offset 0xF0D20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a720_pmu] -force
  assign_bd_address -offset 0xF0D50000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a721_cti] -force
  assign_bd_address -offset 0xF0D40000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a721_dbg] -force
  assign_bd_address -offset 0xF0D70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a721_etm] -force
  assign_bd_address -offset 0xF0D60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_a721_pmu] -force
  assign_bd_address -offset 0xF0CA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_apu_cti] -force
  assign_bd_address -offset 0xF0C60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_apu_ela] -force
  assign_bd_address -offset 0xF0C30000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_apu_etf] -force
  assign_bd_address -offset 0xF0C20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_apu_fun] -force
  assign_bd_address -offset 0xF0F80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_atm] -force
  assign_bd_address -offset 0xF0FA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_cti2a] -force
  assign_bd_address -offset 0xF0FD0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_cti2d] -force
  assign_bd_address -offset 0xF0F40000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_ela2a] -force
  assign_bd_address -offset 0xF0F50000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_ela2b] -force
  assign_bd_address -offset 0xF0F60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_ela2c] -force
  assign_bd_address -offset 0xF0F70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_ela2d] -force
  assign_bd_address -offset 0xF0F20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_fun] -force
  assign_bd_address -offset 0xF0F00000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_cpm_rom] -force
  assign_bd_address -offset 0xF0B80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_fpd_atm] -force
  assign_bd_address -offset 0xF0B70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_fpd_stm] -force
  assign_bd_address -offset 0xF0980000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_coresight_lpd_atm] -force
  assign_bd_address -offset 0xFD1A0000 -range 0x00140000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_crf_0] -force
  assign_bd_address -offset 0xFF5E0000 -range 0x00300000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_crl_0] -force
  assign_bd_address -offset 0xF1260000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_crp_0] -force
  assign_bd_address -offset 0xFD360000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_afi_0] -force
  assign_bd_address -offset 0xFD380000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_afi_2] -force
  assign_bd_address -offset 0xFD5E0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_cci_0] -force
  assign_bd_address -offset 0xFD700000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_gpv_0] -force
  assign_bd_address -offset 0xFD000000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_maincci_0] -force
  assign_bd_address -offset 0xFD390000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_slave_xmpu_0] -force
  assign_bd_address -offset 0xFD610000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_slcr_0] -force
  assign_bd_address -offset 0xFD690000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_slcr_secure_0] -force
  assign_bd_address -offset 0xFD5F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_smmu_0] -force
  assign_bd_address -offset 0xFD800000 -range 0x00800000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_fpd_smmutcu_0] -force
  assign_bd_address -offset 0xFF330000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_0] -force
  assign_bd_address -offset 0xFF340000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_1] -force
  assign_bd_address -offset 0xFF350000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_2] -force
  assign_bd_address -offset 0xFF360000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_3] -force
  assign_bd_address -offset 0xFF370000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_4] -force
  assign_bd_address -offset 0xFF380000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_5] -force
  assign_bd_address -offset 0xFF3A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_6] -force
  assign_bd_address -offset 0xFF3F0000 -range 0x00001000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_buffer] -force
  assign_bd_address -offset 0xFF320000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_pmc] -force
  assign_bd_address -offset 0xFF390000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_pmc_nobuf] -force
  assign_bd_address -offset 0xFF310000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ipi_psm] -force
  assign_bd_address -offset 0xFF9B0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_lpd_afi_0] -force
  assign_bd_address -offset 0xFF0A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_lpd_iou_secure_slcr_0] -force
  assign_bd_address -offset 0xFF080000 -range 0x00020000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_lpd_iou_slcr_0] -force
  assign_bd_address -offset 0xFF410000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_lpd_slcr_0] -force
  assign_bd_address -offset 0xFF510000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_lpd_slcr_secure_0] -force
  assign_bd_address -offset 0xFF990000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_lpd_xppu_0] -force
  assign_bd_address -offset 0xFF960000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ocm_ctrl] -force
  assign_bd_address -offset 0xFFFC0000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ocm_ram_0] -force
  assign_bd_address -offset 0xFF980000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_ocm_xmpu_0] -force
  assign_bd_address -offset 0xF11E0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_aes] -force
  assign_bd_address -offset 0xF11F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_bbram_ctrl] -force
  assign_bd_address -offset 0xF12D0000 -range 0x00001000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_cfi_cframe_0] -force
  assign_bd_address -offset 0xF12B0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_cfu_apb_0] -force
  assign_bd_address -offset 0xF11C0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_dma_0] -force
  assign_bd_address -offset 0xF11D0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_dma_1] -force
  assign_bd_address -offset 0xF1250000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_efuse_cache] -force
  assign_bd_address -offset 0xF1240000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_efuse_ctrl] -force
  assign_bd_address -offset 0xF1110000 -range 0x00050000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_global_0] -force
  assign_bd_address -offset 0xF0310000 -range 0x00008000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_ppu1_mdm_0] -force
  assign_bd_address -offset 0xF2000000 -range 0x00020000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_ram] -force
  assign_bd_address -offset 0xF6000000 -range 0x02000000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_ram_npi] -force
  assign_bd_address -offset 0xF1200000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_rsa] -force
  assign_bd_address -offset 0xF12A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_rtc_0] -force
  assign_bd_address -offset 0xF1210000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_sha] -force
  assign_bd_address -offset 0xF1220000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_slave_boot] -force
  assign_bd_address -offset 0xF2100000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_slave_boot_stream] -force
  assign_bd_address -offset 0xF1270000 -range 0x00030000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_sysmon_0] -force
  assign_bd_address -offset 0xF1230000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_trng] -force
  assign_bd_address -offset 0xF12F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_xmpu_0] -force
  assign_bd_address -offset 0xF1310000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_xppu_0] -force
  assign_bd_address -offset 0xF1300000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_pmc_xppu_npi_0] -force
  assign_bd_address -offset 0xFFC90000 -range 0x0000F000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_psm_global_reg] -force
  assign_bd_address -offset 0xFFE90000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_r5_1_atcm_global] -force
  assign_bd_address -offset 0xFFEB0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_r5_1_btcm_global] -force
  assign_bd_address -offset 0xFFE00000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_r5_tcm_ram_global] -force
  assign_bd_address -offset 0xFF9A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_rpu_0] -force
  assign_bd_address -offset 0xFF000000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_sbsauart_0] -force
  assign_bd_address -offset 0xFF130000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_scntr_0] -force
  assign_bd_address -offset 0xFF140000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_0/Data] [get_bd_addr_segs versal_cips_0/S_AXI_FPD/pspmc_0_psv_scntrs_0] -force
  assign_bd_address -offset 0xFFA80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_0] -force
  assign_bd_address -offset 0xFFA90000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_1] -force
  assign_bd_address -offset 0xFFAA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_2] -force
  assign_bd_address -offset 0xFFAB0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_3] -force
  assign_bd_address -offset 0xFFAC0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_4] -force
  assign_bd_address -offset 0xFFAD0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_5] -force
  assign_bd_address -offset 0xFFAE0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_6] -force
  assign_bd_address -offset 0xFFAF0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_adma_7] -force
  assign_bd_address -offset 0xFD5C0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_apu_0] -force
  assign_bd_address -offset 0xF0800000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_0] -force
  assign_bd_address -offset 0xF0D10000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a720_cti] -force
  assign_bd_address -offset 0xF0D00000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a720_dbg] -force
  assign_bd_address -offset 0xF0D30000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a720_etm] -force
  assign_bd_address -offset 0xF0D20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a720_pmu] -force
  assign_bd_address -offset 0xF0D50000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a721_cti] -force
  assign_bd_address -offset 0xF0D40000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a721_dbg] -force
  assign_bd_address -offset 0xF0D70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a721_etm] -force
  assign_bd_address -offset 0xF0D60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_a721_pmu] -force
  assign_bd_address -offset 0xF0CA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_apu_cti] -force
  assign_bd_address -offset 0xF0C60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_apu_ela] -force
  assign_bd_address -offset 0xF0C30000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_apu_etf] -force
  assign_bd_address -offset 0xF0C20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_apu_fun] -force
  assign_bd_address -offset 0xF0F80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_atm] -force
  assign_bd_address -offset 0xF0FA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_cti2a] -force
  assign_bd_address -offset 0xF0FD0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_cti2d] -force
  assign_bd_address -offset 0xF0F40000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_ela2a] -force
  assign_bd_address -offset 0xF0F50000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_ela2b] -force
  assign_bd_address -offset 0xF0F60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_ela2c] -force
  assign_bd_address -offset 0xF0F70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_ela2d] -force
  assign_bd_address -offset 0xF0F20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_fun] -force
  assign_bd_address -offset 0xF0F00000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_cpm_rom] -force
  assign_bd_address -offset 0xF0B80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_fpd_atm] -force
  assign_bd_address -offset 0xF0B70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_fpd_stm] -force
  assign_bd_address -offset 0xF0980000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_coresight_lpd_atm] -force
  assign_bd_address -offset 0xFC000000 -range 0x01000000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_cpm] -force
  assign_bd_address -offset 0xFD1A0000 -range 0x00140000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_crf_0] -force
  assign_bd_address -offset 0xFF5E0000 -range 0x00300000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_crl_0] -force
  assign_bd_address -offset 0xF1260000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_crp_0] -force
  assign_bd_address -offset 0xFD360000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_afi_0] -force
  assign_bd_address -offset 0xFD380000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_afi_2] -force
  assign_bd_address -offset 0xFD5E0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_cci_0] -force
  assign_bd_address -offset 0xFD700000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_gpv_0] -force
  assign_bd_address -offset 0xFD000000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_maincci_0] -force
  assign_bd_address -offset 0xFD390000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_slave_xmpu_0] -force
  assign_bd_address -offset 0xFD610000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_slcr_0] -force
  assign_bd_address -offset 0xFD690000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_slcr_secure_0] -force
  assign_bd_address -offset 0xFD5F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_smmu_0] -force
  assign_bd_address -offset 0xFD800000 -range 0x00800000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_fpd_smmutcu_0] -force
  assign_bd_address -offset 0xFF330000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_0] -force
  assign_bd_address -offset 0xFF340000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_1] -force
  assign_bd_address -offset 0xFF350000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_2] -force
  assign_bd_address -offset 0xFF360000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_3] -force
  assign_bd_address -offset 0xFF370000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_4] -force
  assign_bd_address -offset 0xFF380000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_5] -force
  assign_bd_address -offset 0xFF3A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_6] -force
  assign_bd_address -offset 0xFF3F0000 -range 0x00001000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_buffer] -force
  assign_bd_address -offset 0xFF320000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_pmc] -force
  assign_bd_address -offset 0xFF390000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_pmc_nobuf] -force
  assign_bd_address -offset 0xFF310000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ipi_psm] -force
  assign_bd_address -offset 0xFF9B0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_lpd_afi_0] -force
  assign_bd_address -offset 0xFF0A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_lpd_iou_secure_slcr_0] -force
  assign_bd_address -offset 0xFF080000 -range 0x00020000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_lpd_iou_slcr_0] -force
  assign_bd_address -offset 0xFF410000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_lpd_slcr_0] -force
  assign_bd_address -offset 0xFF510000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_lpd_slcr_secure_0] -force
  assign_bd_address -offset 0xFF990000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_lpd_xppu_0] -force
  assign_bd_address -offset 0xFF960000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ocm_ctrl] -force
  assign_bd_address -offset 0xFFFC0000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ocm_ram_0] -force
  assign_bd_address -offset 0xFF980000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_ocm_xmpu_0] -force
  assign_bd_address -offset 0xF11E0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_aes] -force
  assign_bd_address -offset 0xF11F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_bbram_ctrl] -force
  assign_bd_address -offset 0xF12D0000 -range 0x00001000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_cfi_cframe_0] -force
  assign_bd_address -offset 0xF12B0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_cfu_apb_0] -force
  assign_bd_address -offset 0xF11C0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_dma_0] -force
  assign_bd_address -offset 0xF11D0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_dma_1] -force
  assign_bd_address -offset 0xF1250000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_efuse_cache] -force
  assign_bd_address -offset 0xF1240000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_efuse_ctrl] -force
  assign_bd_address -offset 0xF1110000 -range 0x00050000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_global_0] -force
  assign_bd_address -offset 0xF0310000 -range 0x00008000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_ppu1_mdm_0] -force
  assign_bd_address -offset 0xF2000000 -range 0x00020000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_ram] -force
  assign_bd_address -offset 0xF6000000 -range 0x02000000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_ram_npi] -force
  assign_bd_address -offset 0xF1200000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_rsa] -force
  assign_bd_address -offset 0xF12A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_rtc_0] -force
  assign_bd_address -offset 0xF1210000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_sha] -force
  assign_bd_address -offset 0xF1220000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_slave_boot] -force
  assign_bd_address -offset 0xF2100000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_slave_boot_stream] -force
  assign_bd_address -offset 0xF1270000 -range 0x00030000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_sysmon_0] -force
  assign_bd_address -offset 0xF1230000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_trng] -force
  assign_bd_address -offset 0xF12F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_xmpu_0] -force
  assign_bd_address -offset 0xF1310000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_xppu_0] -force
  assign_bd_address -offset 0xF1300000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_pmc_xppu_npi_0] -force
  assign_bd_address -offset 0xFFC90000 -range 0x0000F000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_psm_global_reg] -force
  assign_bd_address -offset 0xFFE90000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_r5_1_atcm_global] -force
  assign_bd_address -offset 0xFFEB0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_r5_1_btcm_global] -force
  assign_bd_address -offset 0xFFE00000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_r5_tcm_ram_global] -force
  assign_bd_address -offset 0xFF9A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_rpu_0] -force
  assign_bd_address -offset 0xFF000000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_sbsauart_0] -force
  assign_bd_address -offset 0xFF130000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_scntr_0] -force
  assign_bd_address -offset 0xFF140000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_1/Data] [get_bd_addr_segs versal_cips_0/S_AXI_LPD/pspmc_0_psv_scntrs_0] -force
  assign_bd_address -offset 0xFFA80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_0] -force
  assign_bd_address -offset 0xFFA90000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_1] -force
  assign_bd_address -offset 0xFFAA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_2] -force
  assign_bd_address -offset 0xFFAB0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_3] -force
  assign_bd_address -offset 0xFFAC0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_4] -force
  assign_bd_address -offset 0xFFAD0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_5] -force
  assign_bd_address -offset 0xFFAE0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_6] -force
  assign_bd_address -offset 0xFFAF0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_adma_7] -force
  assign_bd_address -offset 0xFD5C0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_apu_0] -force
  assign_bd_address -offset 0xF0800000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_0] -force
  assign_bd_address -offset 0xF0D10000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a720_cti] -force
  assign_bd_address -offset 0xF0D00000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a720_dbg] -force
  assign_bd_address -offset 0xF0D30000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a720_etm] -force
  assign_bd_address -offset 0xF0D20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a720_pmu] -force
  assign_bd_address -offset 0xF0D50000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a721_cti] -force
  assign_bd_address -offset 0xF0D40000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a721_dbg] -force
  assign_bd_address -offset 0xF0D70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a721_etm] -force
  assign_bd_address -offset 0xF0D60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_a721_pmu] -force
  assign_bd_address -offset 0xF0CA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_apu_cti] -force
  assign_bd_address -offset 0xF0C60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_apu_ela] -force
  assign_bd_address -offset 0xF0C30000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_apu_etf] -force
  assign_bd_address -offset 0xF0C20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_apu_fun] -force
  assign_bd_address -offset 0xF0F80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_atm] -force
  assign_bd_address -offset 0xF0FA0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_cti2a] -force
  assign_bd_address -offset 0xF0FD0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_cti2d] -force
  assign_bd_address -offset 0xF0F40000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_ela2a] -force
  assign_bd_address -offset 0xF0F50000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_ela2b] -force
  assign_bd_address -offset 0xF0F60000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_ela2c] -force
  assign_bd_address -offset 0xF0F70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_ela2d] -force
  assign_bd_address -offset 0xF0F20000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_fun] -force
  assign_bd_address -offset 0xF0F00000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_cpm_rom] -force
  assign_bd_address -offset 0xF0B80000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_fpd_atm] -force
  assign_bd_address -offset 0xF0B70000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_fpd_stm] -force
  assign_bd_address -offset 0xF0980000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_coresight_lpd_atm] -force
  assign_bd_address -offset 0xFD1A0000 -range 0x00140000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_crf_0] -force
  assign_bd_address -offset 0xFF5E0000 -range 0x00300000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_crl_0] -force
  assign_bd_address -offset 0xF1260000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_crp_0] -force
  assign_bd_address -offset 0xFD360000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_afi_0] -force
  assign_bd_address -offset 0xFD380000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_afi_2] -force
  assign_bd_address -offset 0xFD5E0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_cci_0] -force
  assign_bd_address -offset 0xFD700000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_gpv_0] -force
  assign_bd_address -offset 0xFD000000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_maincci_0] -force
  assign_bd_address -offset 0xFD390000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_slave_xmpu_0] -force
  assign_bd_address -offset 0xFD610000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_slcr_0] -force
  assign_bd_address -offset 0xFD690000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_slcr_secure_0] -force
  assign_bd_address -offset 0xFD5F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_smmu_0] -force
  assign_bd_address -offset 0xFD800000 -range 0x00800000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_fpd_smmutcu_0] -force
  assign_bd_address -offset 0xFF330000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_0] -force
  assign_bd_address -offset 0xFF340000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_1] -force
  assign_bd_address -offset 0xFF350000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_2] -force
  assign_bd_address -offset 0xFF360000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_3] -force
  assign_bd_address -offset 0xFF370000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_4] -force
  assign_bd_address -offset 0xFF380000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_5] -force
  assign_bd_address -offset 0xFF3A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_6] -force
  assign_bd_address -offset 0xFF3F0000 -range 0x00001000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_buffer] -force
  assign_bd_address -offset 0xFF320000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_pmc] -force
  assign_bd_address -offset 0xFF390000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_pmc_nobuf] -force
  assign_bd_address -offset 0xFF310000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ipi_psm] -force
  assign_bd_address -offset 0xFF9B0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_lpd_afi_0] -force
  assign_bd_address -offset 0xFF0A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_lpd_iou_secure_slcr_0] -force
  assign_bd_address -offset 0xFF080000 -range 0x00020000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_lpd_iou_slcr_0] -force
  assign_bd_address -offset 0xFF410000 -range 0x00100000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_lpd_slcr_0] -force
  assign_bd_address -offset 0xFF510000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_lpd_slcr_secure_0] -force
  assign_bd_address -offset 0xFF990000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_lpd_xppu_0] -force
  assign_bd_address -offset 0xFF960000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ocm_ctrl] -force
  assign_bd_address -offset 0xFFFC0000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ocm_ram_0] -force
  assign_bd_address -offset 0xFF980000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_ocm_xmpu_0] -force
  assign_bd_address -offset 0xF11E0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_aes] -force
  assign_bd_address -offset 0xF11F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_bbram_ctrl] -force
  assign_bd_address -offset 0xF12D0000 -range 0x00001000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_cfi_cframe_0] -force
  assign_bd_address -offset 0xF12B0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_cfu_apb_0] -force
  assign_bd_address -offset 0xF11C0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_dma_0] -force
  assign_bd_address -offset 0xF11D0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_dma_1] -force
  assign_bd_address -offset 0xF1250000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_efuse_cache] -force
  assign_bd_address -offset 0xF1240000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_efuse_ctrl] -force
  assign_bd_address -offset 0xF1110000 -range 0x00050000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_global_0] -force
  assign_bd_address -offset 0xF0310000 -range 0x00008000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_ppu1_mdm_0] -force
  assign_bd_address -offset 0xF2000000 -range 0x00020000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_ram] -force
  assign_bd_address -offset 0xF6000000 -range 0x02000000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_ram_npi] -force
  assign_bd_address -offset 0xF1200000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_rsa] -force
  assign_bd_address -offset 0xF12A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_rtc_0] -force
  assign_bd_address -offset 0xF1210000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_sha] -force
  assign_bd_address -offset 0xF1220000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_slave_boot] -force
  assign_bd_address -offset 0xF2100000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_slave_boot_stream] -force
  assign_bd_address -offset 0xF1270000 -range 0x00030000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_sysmon_0] -force
  assign_bd_address -offset 0xF1230000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_trng] -force
  assign_bd_address -offset 0xF12F0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_xmpu_0] -force
  assign_bd_address -offset 0xF1310000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_xppu_0] -force
  assign_bd_address -offset 0xF1300000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_pmc_xppu_npi_0] -force
  assign_bd_address -offset 0xFFC90000 -range 0x0000F000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_psm_global_reg] -force
  assign_bd_address -offset 0xFFE90000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_r5_1_atcm_global] -force
  assign_bd_address -offset 0xFFEB0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_r5_1_btcm_global] -force
  assign_bd_address -offset 0xFFE00000 -range 0x00040000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_r5_tcm_ram_global] -force
  assign_bd_address -offset 0xFF9A0000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_rpu_0] -force
  assign_bd_address -offset 0xFF000000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_sbsauart_0] -force
  assign_bd_address -offset 0xFF130000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_scntr_0] -force
  assign_bd_address -offset 0xFF140000 -range 0x00010000 -target_address_space [get_bd_addr_spaces axi_traffic_gen_2/Data] [get_bd_addr_segs versal_cips_0/S_AXI_GP2/pspmc_0_psv_scntrs_0] -force
  assign_bd_address -offset 0xA4000000 -range 0x00004000 -target_address_space [get_bd_addr_spaces versal_cips_0/M_AXI_FPD] [get_bd_addr_segs axi_bram_ctrl_0/S_AXI/Mem0] -force


  # Restore current instance
  current_bd_instance $oldCurInst

  validate_bd_design
  save_bd_design
}
# End of create_root_design()


##################################################################
# MAIN FLOW
##################################################################

create_root_design ""


