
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
   common::send_gid_msg -ssname BD::TCL -id 2040 -severity "WARNING" "This script was generated using Vivado <$scripts_vivado_version> without IP versions in the create_bd_cell commands, but is now being run in <$current_vivado_version> of Vivado. There may have been major IP version changes between Vivado <$scripts_vivado_version> and <$current_vivado_version>, which could impact the parameter settings of the IPs."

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
   create_project project_1 myproj -part xcvp1802-lsvc4072-2MP-e-S-es1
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
xilinx.com:ip:versal_cips:*\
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
  set versal_cips_0 [ create_bd_cell -type ip -vlnv xilinx.com:ip:versal_cips versal_cips_0 ]
  set_property -dict [list \
    CONFIG.DEVICE_INTEGRITY_MODE {Custom} \
    CONFIG.PS_PMC_CONFIG { \
      DEVICE_INTEGRITY_MODE {Custom} \
      PMC_TAMPER_SUP0 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 0} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_202}}\
\
      PMC_TAMPER_SUP0_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 0} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_109}} \
      PMC_TAMPER_SUP0_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 0} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_115}} \
      PMC_TAMPER_SUP0_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 0} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_121}} \
      PMC_TAMPER_SUP1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 1} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_203}}\
\
      PMC_TAMPER_SUP10 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 10} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_202}}\
\
      PMC_TAMPER_SUP10_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 10} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_109}} \
      PMC_TAMPER_SUP10_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 10} {TH_HIGH 2.000000} {TH_LOW 0.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_115}} \
      PMC_TAMPER_SUP10_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 10} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_121}} \
      PMC_TAMPER_SUP11 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 11} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_203}}\
\
      PMC_TAMPER_SUP11_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 11} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_110}} \
      PMC_TAMPER_SUP11_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 11} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_116}} \
      PMC_TAMPER_SUP11_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 11} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_122}} \
      PMC_TAMPER_SUP12 {{ADC_MODE {1 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N LPD_MIO0_502} {IO_P GND_502} {SUPPLY_NUM 12} {TH_HIGH 1.000000} {TH_LOW 0.000000} {TH_MAX 1.000000} {TH_MIN 0.000000} {VOLTAGE\
vauxp6/vauxn6}} \
      PMC_TAMPER_SUP12_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 12} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_111}} \
      PMC_TAMPER_SUP12_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 12} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_117}} \
      PMC_TAMPER_SUP12_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 12} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_123}} \
      PMC_TAMPER_SUP13 {{ADC_MODE {1 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N GND_500} {IO_P GND_501} {SUPPLY_NUM 13} {TH_HIGH 1.000000} {TH_LOW 0.000000} {TH_MAX 1.000000} {TH_MIN 0.000000} {VOLTAGE\
vauxp1/vauxn1}} \
      PMC_TAMPER_SUP13_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 13} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_112}} \
      PMC_TAMPER_SUP13_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 13} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_118}} \
      PMC_TAMPER_SUP13_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 13} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_124}} \
      PMC_TAMPER_SUP14 {{ADC_MODE {1 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N GND_501} {IO_P GND_500} {SUPPLY_NUM 14} {TH_HIGH 1.000000} {TH_LOW 0.000000} {TH_MAX 1.000000} {TH_MIN 0.000000} {VOLTAGE\
vauxp0/vauxn0}} \
      PMC_TAMPER_SUP14_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 14} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_207}} \
      PMC_TAMPER_SUP14_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 14} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_213}} \
      PMC_TAMPER_SUP14_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 14} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_219}} \
      PMC_TAMPER_SUP15 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 15} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTYP_AVCCAUX_102}}\
\
      PMC_TAMPER_SUP15_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 15} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_208}} \
      PMC_TAMPER_SUP15_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 15} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_214}} \
      PMC_TAMPER_SUP15_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 15} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_220}} \
      PMC_TAMPER_SUP16 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 16} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTYP_AVCCAUX_103}}\
\
      PMC_TAMPER_SUP16_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 16} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_209}} \
      PMC_TAMPER_SUP16_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 16} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_215}} \
      PMC_TAMPER_SUP16_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 16} {TH_HIGH 2.000000} {TH_LOW 0.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_221}} \
      PMC_TAMPER_SUP17 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 17} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTYP_AVCCAUX_104}}\
\
      PMC_TAMPER_SUP17_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 17} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_210}} \
      PMC_TAMPER_SUP17_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 17} {TH_HIGH 2.000000} {TH_LOW 0.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_216}} \
      PMC_TAMPER_SUP17_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 17} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_222}} \
      PMC_TAMPER_SUP18 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 18} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCO_711}}\
\
      PMC_TAMPER_SUP18_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 18} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_211}} \
      PMC_TAMPER_SUP18_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 18} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_217}} \
      PMC_TAMPER_SUP18_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 18} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_223}} \
      PMC_TAMPER_SUP19 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 19} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCO_701}}\
\
      PMC_TAMPER_SUP19_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 19} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_212}} \
      PMC_TAMPER_SUP19_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 19} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_218}} \
      PMC_TAMPER_SUP19_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 19} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_224}} \
      PMC_TAMPER_SUP1_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 1} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_110}} \
      PMC_TAMPER_SUP1_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 1} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_116}} \
      PMC_TAMPER_SUP1_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 1} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_122}} \
      PMC_TAMPER_SUP2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 2} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_204}}\
\
      PMC_TAMPER_SUP20 {{ADC_MODE {4 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 20} {TH_HIGH 4.000000} {TH_LOW 0.000000} {TH_MAX 4.000000} {TH_MIN 0.000000} {VOLTAGE VCCO_500}}\
\
      PMC_TAMPER_SUP20_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 20} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_109}} \
      PMC_TAMPER_SUP20_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 20} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_115}} \
      PMC_TAMPER_SUP20_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 20} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_121}} \
      PMC_TAMPER_SUP21 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 21} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCC_PSLP}}\
\
      PMC_TAMPER_SUP21_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 21} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_110}} \
      PMC_TAMPER_SUP21_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 21} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_116}} \
      PMC_TAMPER_SUP21_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 21} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_122}} \
      PMC_TAMPER_SUP22 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 22} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCC_PSFP}}\
\
      PMC_TAMPER_SUP22_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 22} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_111}} \
      PMC_TAMPER_SUP22_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 22} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_117}} \
      PMC_TAMPER_SUP22_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 22} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_123}} \
      PMC_TAMPER_SUP23 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 23} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VP_VN}}\
\
      PMC_TAMPER_SUP23_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 23} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_112}} \
      PMC_TAMPER_SUP23_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 23} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_118}} \
      PMC_TAMPER_SUP23_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 23} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_124}} \
      PMC_TAMPER_SUP24 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 24} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCC_SOC}}\
\
      PMC_TAMPER_SUP24_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 24} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_207}} \
      PMC_TAMPER_SUP24_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 24} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_213}} \
      PMC_TAMPER_SUP24_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 24} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_219}} \
      PMC_TAMPER_SUP25 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 25} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCC_RAM}}\
\
      PMC_TAMPER_SUP25_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 25} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_208}} \
      PMC_TAMPER_SUP25_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 25} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_214}} \
      PMC_TAMPER_SUP25_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 25} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_220}} \
      PMC_TAMPER_SUP26 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 26} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCC_PMC}}\
\
      PMC_TAMPER_SUP26_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 26} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_209}} \
      PMC_TAMPER_SUP26_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 26} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_215}} \
      PMC_TAMPER_SUP26_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 26} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_221}} \
      PMC_TAMPER_SUP27 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 27} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCC_BATT}}\
\
      PMC_TAMPER_SUP27_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 27} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_210}} \
      PMC_TAMPER_SUP27_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 27} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_216}} \
      PMC_TAMPER_SUP27_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 27} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_222}} \
      PMC_TAMPER_SUP28 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 28} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCINT}} \
      PMC_TAMPER_SUP28_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 28} {TH_HIGH 2.000000} {TH_LOW 0.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_211}} \
      PMC_TAMPER_SUP28_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 28} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_217}} \
      PMC_TAMPER_SUP28_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 28} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_223}} \
      PMC_TAMPER_SUP29 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 29} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCAUX_SMON}}\
\
      PMC_TAMPER_SUP29_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 29} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_212}} \
      PMC_TAMPER_SUP29_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 29} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_218}} \
      PMC_TAMPER_SUP29_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 29} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVTT_224}} \
      PMC_TAMPER_SUP2_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 2} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_111}} \
      PMC_TAMPER_SUP2_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 2} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_117}} \
      PMC_TAMPER_SUP2_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 2} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_123}} \
      PMC_TAMPER_SUP3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 3} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_205}}\
\
      PMC_TAMPER_SUP30 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 30} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCAUX_PMC}}\
\
      PMC_TAMPER_SUP30_1 {{ADC_MODE none} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 30} {TH_HIGH 0} {TH_LOW 0} {TH_MAX 0} {TH_MIN 0} {VOLTAGE none}} \
      PMC_TAMPER_SUP30_2 {{ADC_MODE none} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 30} {TH_HIGH 0} {TH_LOW 0} {TH_MAX 0} {TH_MIN 0} {VOLTAGE none}} \
      PMC_TAMPER_SUP30_3 {{ADC_MODE none} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 30} {TH_HIGH 0} {TH_LOW 0} {TH_MAX 0} {TH_MIN 0} {VOLTAGE none}} \
      PMC_TAMPER_SUP31 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 31} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE VCCAUX}}\
\
      PMC_TAMPER_SUP3_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 3} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_112}} \
      PMC_TAMPER_SUP3_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 3} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_118}} \
      PMC_TAMPER_SUP3_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 3} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_124}} \
      PMC_TAMPER_SUP4 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 4} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_206}}\
\
      PMC_TAMPER_SUP4_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 4} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_207}} \
      PMC_TAMPER_SUP4_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 1} {ENABLE 1} {SUPPLY_NUM 4} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_213}} \
      PMC_TAMPER_SUP4_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 4} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_219}} \
      PMC_TAMPER_SUP5 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 5} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_202}}\
\
      PMC_TAMPER_SUP5_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 5} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_208}} \
      PMC_TAMPER_SUP5_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 5} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_214}} \
      PMC_TAMPER_SUP5_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 5} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_220}} \
      PMC_TAMPER_SUP6 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 6} {TH_HIGH 2.000000} {TH_LOW 0.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_203}}\
\
      PMC_TAMPER_SUP6_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 6} {TH_HIGH 2.000000} {TH_LOW 1} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_209}} \
      PMC_TAMPER_SUP6_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 6} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_215}} \
      PMC_TAMPER_SUP6_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 6} {TH_HIGH 2.000000} {TH_LOW 1.5} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_221}} \
      PMC_TAMPER_SUP7 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 7} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_205}}\
\
      PMC_TAMPER_SUP7_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 7} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_210}} \
      PMC_TAMPER_SUP7_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 7} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_216}} \
      PMC_TAMPER_SUP7_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 7} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_222}} \
      PMC_TAMPER_SUP8 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 8} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_204}}\
\
      PMC_TAMPER_SUP8_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 8} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_211}} \
      PMC_TAMPER_SUP8_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 8} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_217}} \
      PMC_TAMPER_SUP8_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 8} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_223}} \
      PMC_TAMPER_SUP9 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {IO_N none} {IO_P none} {SUPPLY_NUM 9} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCC_206}}\
\
      PMC_TAMPER_SUP9_1 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 9} {TH_HIGH 1} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_212}} \
      PMC_TAMPER_SUP9_2 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 9} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_218}} \
      PMC_TAMPER_SUP9_3 {{ADC_MODE {2 V unipolar}} {AVG_ENABLE 0} {ENABLE 1} {SUPPLY_NUM 9} {TH_HIGH 2.000000} {TH_LOW 0.000000} {TH_MAX 2.000000} {TH_MIN 0.000000} {VOLTAGE GTM_AVCCAUX_224}} \
      PMC_TAMPER_SUP_0_31_ENABLE {1} \
      PMC_TAMPER_SUP_0_31_ENABLE_1 {1} \
      PMC_TAMPER_SUP_0_31_ENABLE_2 {1} \
      PMC_TAMPER_SUP_0_31_ENABLE_3 {1} \
      PMC_TAMPER_SUP_0_31_ERASE_BBRAM {1} \
      PMC_TAMPER_SUP_0_31_ERASE_BBRAM_1 {1} \
      PMC_TAMPER_SUP_0_31_ERASE_BBRAM_2 {1} \
      PMC_TAMPER_SUP_0_31_ERASE_BBRAM_3 {1} \
      PMC_TAMPER_SUP_0_31_RESPONSE {SEC LOCKDOWN} \
      PMC_TAMPER_SUP_0_31_RESPONSE_1 {SYS INTERRUPT} \
      PMC_TAMPER_SUP_0_31_RESPONSE_2 {SEC LOCKDOWN IO TRI-STATE} \
      PMC_TAMPER_SUP_0_31_RESPONSE_3 {SYS RESET} \
      SMON_ALARMS {Set_Alarms_On} \
      SMON_ENABLE_TEMP_AVERAGING {0} \
      SMON_MEAS0 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCCAUX_109} {SUPPLY_NUM 56}} \
      SMON_MEAS104 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVTT_224} {SUPPLY_NUM 67}} \
      SMON_MEAS119 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTYP_AVTT_102} {SUPPLY_NUM 44}} \
      SMON_MEAS12 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCCAUX_202} {SUPPLY_NUM 46}} \
      SMON_MEAS126 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCCAUX} {SUPPLY_NUM 39}} \
      SMON_MEAS127 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCCAUX_PMC} {SUPPLY_NUM 40}} \
      SMON_MEAS128 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCCAUX_SMON} {SUPPLY_NUM 41}} \
      SMON_MEAS129 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCCINT} {SUPPLY_NUM 38}} \
      SMON_MEAS130 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {4 V unipolar}} {NAME VCCO_500} {SUPPLY_NUM 43}} \
      SMON_MEAS147 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_BATT} {SUPPLY_NUM 32}} \
      SMON_MEAS148 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_PMC} {SUPPLY_NUM 33}} \
      SMON_MEAS149 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_PSFP} {SUPPLY_NUM 34}} \
      SMON_MEAS150 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_PSLP} {SUPPLY_NUM 35}} \
      SMON_MEAS151 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_RAM} {SUPPLY_NUM 36}} \
      SMON_MEAS152 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME VCC_SOC} {SUPPLY_NUM 37}} \
      SMON_MEAS153 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME VP_VN} {SUPPLY_NUM 42}} \
      SMON_MEAS22 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCCAUX_212} {SUPPLY_NUM 57}} \
      SMON_MEAS28 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCCAUX_218} {SUPPLY_NUM 63}} \
      SMON_MEAS34 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCCAUX_224} {SUPPLY_NUM 69}} \
      SMON_MEAS35 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCC_109} {SUPPLY_NUM 52}} \
      SMON_MEAS39 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCC_115} {SUPPLY_NUM 58}} \
      SMON_MEAS4 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCCAUX_115} {SUPPLY_NUM 62}} \
      SMON_MEAS43 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCC_121} {SUPPLY_NUM 64}} \
      SMON_MEAS47 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCC_202} {SUPPLY_NUM 45}} \
      SMON_MEAS57 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCC_212} {SUPPLY_NUM 53}} \
      SMON_MEAS63 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 1} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCC_218} {SUPPLY_NUM 59}} \
      SMON_MEAS69 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCC_224} {SUPPLY_NUM 65}} \
      SMON_MEAS70 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVTT_109} {SUPPLY_NUM 54}} \
      SMON_MEAS74 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVTT_115} {SUPPLY_NUM 60}} \
      SMON_MEAS78 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVTT_121} {SUPPLY_NUM 66}} \
      SMON_MEAS8 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVCCAUX_121} {SUPPLY_NUM 68}} \
      SMON_MEAS92 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVTT_212} {SUPPLY_NUM 55}} \
      SMON_MEAS98 {{ALARM_ENABLE 1} {ALARM_LOWER 0.00} {ALARM_UPPER 2.00} {AVERAGE_EN 0} {ENABLE 1} {MODE {2 V unipolar}} {NAME GTM_AVTT_218} {SUPPLY_NUM 61}} \
      SMON_TEMP_AVERAGING_SAMPLES {0} \
      SMON_VAUX_CH0 {{ALARM_ENABLE 1} {ALARM_LOWER 0} {ALARM_UPPER 0} {AVERAGE_EN 1} {ENABLE 1} {IO_N PMC_MIO0_501} {IO_P PMC_MIO0_500} {MODE {1 V unipolar}} {NAME VAUX_CH0} {SUPPLY_NUM 47}} \
      SMON_VAUX_CH11 {{ALARM_ENABLE 0} {ALARM_LOWER 0} {ALARM_UPPER 1} {AVERAGE_EN 0} {ENABLE 1} {IO_N PMC_MIO11_501} {IO_P PMC_MIO11_500} {MODE {1 V unipolar}} {NAME VAUX_CH11} {SUPPLY_NUM 50}} \
      SMON_VAUX_CH15 {{ALARM_ENABLE 0} {ALARM_LOWER 0} {ALARM_UPPER 1} {AVERAGE_EN 0} {ENABLE 1} {IO_N PMC_MIO15_501} {IO_P PMC_MIO15_500} {MODE {1 V unipolar}} {NAME VAUX_CH15} {SUPPLY_NUM 51}} \
      SMON_VAUX_CH4 {{ALARM_ENABLE 1} {ALARM_LOWER 0} {ALARM_UPPER 0} {AVERAGE_EN 1} {ENABLE 1} {IO_N PMC_MIO4_501} {IO_P PMC_MIO4_500} {MODE {1 V unipolar}} {NAME VAUX_CH4} {SUPPLY_NUM 48}} \
      SMON_VAUX_CH7 {{ALARM_ENABLE 0} {ALARM_LOWER 0} {ALARM_UPPER 1} {AVERAGE_EN 0} {ENABLE 1} {IO_N PMC_MIO7_501} {IO_P PMC_MIO7_500} {MODE {1 V unipolar}} {NAME VAUX_CH7} {SUPPLY_NUM 49}} \
      SMON_VOLTAGE_AVERAGING_SAMPLES {16} \
    } \
    CONFIG.PS_PMC_CONFIG_APPLIED {1} \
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


