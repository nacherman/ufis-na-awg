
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
   create_project project_1 myproj -part xcvc1902-vsva2197-2MP-e-S
   set_property BOARD_PART xilinx.com:vck190:part0:3.1 [current_project]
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

  # Create instance: versal_cips_0, and set properties
  set versal_cips_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:versal_cips:3.3 versal_cips_0 ]
  set_property -dict [list \
    CONFIG.DEVICE_INTEGRITY_MODE {Custom} \
    CONFIG.IO_CONFIG_MODE {Custom} \
    CONFIG.PS_PMC_CONFIG { \
      DEVICE_INTEGRITY_MODE {Custom} \
      IO_CONFIG_MODE {Custom} \
      PMC_EXTERNAL_TAMPER {{ENABLE 0} {IO {PMC_MIO 12}}} \
      PMC_TAMPER_EXTMIO_ENABLE {1} \
      PMC_TAMPER_EXTMIO_ERASE_BBRAM {1} \
      PMC_TAMPER_EXTMIO_RESPONSE {NONE} \
      PMC_TAMPER_GLITCHDETECT_ENABLE {1} \
      PMC_TAMPER_GLITCHDETECT_ERASE_BBRAM {1} \
      PMC_TAMPER_GLITCHDETECT_RESPONSE {SEC LOCKDOWN} \
      PMC_TAMPER_JTAGDETECT_ENABLE {1} \
      PMC_TAMPER_JTAGDETECT_ERASE_BBRAM {1} \
      PMC_TAMPER_JTAGDETECT_RESPONSE {SYS RESET} \
      PMC_TAMPER_SUP0 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 0} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCINT}}\
\
      PMC_TAMPER_SUP1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 1} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCAUX}}\
\
      PMC_TAMPER_SUP2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 2} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTY_AVCCAUX_103}}\
\
      PMC_TAMPER_SUP3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 3} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTY_AVCC_201}}\
\
      PMC_TAMPER_SUP4 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 4} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTY_AVTT_104}}\
\
      PMC_TAMPER_SUP5 {{ADC_MODE {1 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N GND_306} {IO_P IO_L0N_306} {SUPPLY_NUM 5} {TH_HIGH 1.000000} {TH_LOW 0.000000} {TH_MAX 1.000000} {TH_MIN 0.000000} {VOLTAGE\
vauxp0/vauxn0}} \
      PMC_TAMPER_SUP6 {{ADC_MODE {4 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 6} {TH_HIGH 4.000000} {TH_LOW 0.000000} {TH_MAX 4.000000} {TH_MIN 0.000000} {VOLTAGE VCCO_503}}\
\
      PMC_TAMPER_SUP7 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 7} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VP_VN}}\
\
      PMC_TAMPER_SUP_0_31_ENABLE {1} \
      PMC_TAMPER_SUP_0_31_ERASE_BBRAM {1} \
      PMC_TAMPER_SUP_0_31_RESPONSE {SEC LOCKDOWN} \
      PMC_TAMPER_TEMPERATURE_ENABLE {1} \
      PMC_TAMPER_TEMPERATURE_ERASE_BBRAM {1} \
      PMC_TAMPER_TEMPERATURE_RESPONSE {SEC LOCKDOWN} \
      PS_UART0_PERIPHERAL {{ENABLE 1} {IO {PMC_MIO 42 .. 43}}} \
      SMON_ALARMS {Set_Alarms_On} \
      SMON_ENABLE_TEMP_AVERAGING {0} \
      SMON_MEAS36 {{ALARM_ENABLE 0} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCCINT} {SUPPLY_NUM 40}} \
      SMON_MEAS55 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_BATT} {SUPPLY_NUM 32}} \
      SMON_MEAS56 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_PMC} {SUPPLY_NUM 33}} \
      SMON_MEAS57 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_PSFP} {SUPPLY_NUM 34}} \
      SMON_MEAS58 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_PSLP} {SUPPLY_NUM 35}} \
      SMON_MEAS59 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_RAM} {SUPPLY_NUM 36}} \
      SMON_MEAS60 {{ALARM_ENABLE 0} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_SOC} {SUPPLY_NUM 37}} \
      SMON_TEMP_AVERAGING_SAMPLES {0} \
      SMON_VAUX_CH0 {{ALARM_ENABLE 1} {ALARM_LOWER 0} {ALARM_UPPER 0} {AVERAGE_EN 1} {ENABLE 1} {IO_N PMC_MIO0_501} {IO_P PMC_MIO0_500} {MODE {1 V unipolar}} {NAME VAUX_CH0} {SUPPLY_NUM 38}} \
      SMON_VAUX_CH1 {{ALARM_ENABLE 0} {ALARM_LOWER 0} {ALARM_UPPER 0} {AVERAGE_EN 1} {ENABLE 1} {IO_N PMC_MIO1_501} {IO_P PMC_MIO1_500} {MODE {1 V unipolar}} {NAME VAUX_CH1} {SUPPLY_NUM 39}} \
      SMON_VAUX_CH2 {{ALARM_ENABLE 1} {ALARM_LOWER 0} {ALARM_UPPER 0} {AVERAGE_EN 0} {ENABLE 1} {IO_N PMC_MIO2_501} {IO_P PMC_MIO2_500} {MODE {1 V unipolar}} {NAME VAUX_CH2} {SUPPLY_NUM 41}} \
      SMON_VOLTAGE_AVERAGING_SAMPLES {16} \
    } \
  ] $versal_cips_0


  # Create port connections

  # Create address segments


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


