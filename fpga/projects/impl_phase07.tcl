#============================================================================
# Project:  UFIS_NA AWG System
# File:     impl_phase07.tcl
# Author:   Nils_Achermann
# Date:     2026-03-21
# Version:  1.0
#
# Description:
#   Phase 07 implementation script.
#   Adds coeff_fifo.v and coeff_fifo_bank.v (4-channel async FIFO bank)
#   and modifies the block design to add the Xilinx AXI DMA IP.
#
#   Block design modifications:
#     1. Expand axi_interconnect_0: 1 master -> 2 masters
#     2. Add axi_dma_0 (MM2S only, 64-bit, simple DMA, burst=256)
#     3. Connect axi_dma_0/S_AXI_LITE to axi_interconnect_0/M01_AXI
#     4. Connect axi_dma_0/M_AXI_MM2S to processing_system7_0/S_AXI_HP0
#     5. Export axi_dma_0/M_AXIS_MM2S as external port "dma_mm2s"
#     6. Assign AXI DMA address: 0x40400000 (64K, via GP0)
#     7. Assign HP0 DDR address space for DMA memory access
#     8. Validate, save, regenerate system_wrapper
#
#   RTL additions:
#     - coeff_fifo.v    : single-channel XPM async FIFO wrapper
#     - coeff_fifo_bank.v : 4-channel bank with AXI-Stream demuxer
#     - ufis_na_top.v   : updated to v5.0 (Phase 07 integration)
#
#   Steps:
#     1. Open ufis_na_awg project
#     2. Modify block design (add DMA IP, export stream port)
#     3. Generate output products and re-synthesize BD wrapper
#     4. Add new RTL source files
#     5. Synthesis -- check BRAM usage (expect 4 BRAM for FIFOs)
#     6. Implementation + bitstream
#     7. Post-impl reports (timing, utilisation, CDC)
#     8. Copy bitstream to fpga/bitstreams/phase07/
#
# License:  Proprietary -- All rights reserved
#============================================================================

set proj_dir   [file normalize [file dirname [info script]]]
set rtl_dir    "$proj_dir/reference_hdl/rtl"
set proj_file  "$proj_dir/ufis_na_awg/ufis_na_awg.xpr"
set report_dir "$proj_dir/reference_hdl/reports"
set bs_dir     "/home/user/awg_project/fpga/bitstreams/phase07"

file mkdir $report_dir
file mkdir $bs_dir

puts "=== Phase 07: Opening ufis_na_awg project ==="
open_project $proj_file

# ============================================================================
# Step 1: Block Design Modification -- Add AXI DMA IP
# ============================================================================
puts "=== Phase 07: Opening block design for modification ==="
set bd_file [get_files -filter {FILE_TYPE == "Block Designs"}]
open_bd_design $bd_file

# 1a. Expand axi_interconnect_0 to 2 masters (M00_AXI: awg_registers, M01_AXI: DMA S_AXI_LITE)
puts "  Expanding axi_interconnect_0 to 2 masters..."
set_property CONFIG.NUM_MI 2 [get_bd_cells axi_interconnect_0]

# 1b. Wire new M01 clock and reset on the interconnect
connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] \
               [get_bd_pins axi_interconnect_0/M01_ACLK]
connect_bd_net [get_bd_pins rst_100/peripheral_aresetn] \
               [get_bd_pins axi_interconnect_0/M01_ARESETN]

# 1c. Add AXI DMA IP (MM2S only, no Scatter-Gather, 64-bit, burst=256)
puts "  Adding axi_dma_0 IP..."
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 axi_dma_0

set_property -dict {
    CONFIG.c_include_mm2s                {1}
    CONFIG.c_include_s2mm                {0}
    CONFIG.c_m_axi_mm2s_data_width       {64}
    CONFIG.c_mm2s_burst_size             {256}
    CONFIG.c_include_sg                  {0}
    CONFIG.c_sg_include_stscntrl_strm    {0}
    CONFIG.c_sg_length_width             {23}
    CONFIG.c_addr_width                  {32}
} [get_bd_cells axi_dma_0]

# 1d. Connect clocks and resets to DMA (both S_AXI_LITE and M_AXI_MM2S use 100 MHz)
connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] \
               [get_bd_pins axi_dma_0/s_axi_lite_aclk]
connect_bd_net [get_bd_pins clk_wiz_0/clk_out2] \
               [get_bd_pins axi_dma_0/m_axi_mm2s_aclk]
connect_bd_net [get_bd_pins rst_100/peripheral_aresetn] \
               [get_bd_pins axi_dma_0/axi_resetn]

# 1e. Connect DMA S_AXI_LITE to interconnect M01_AXI
connect_bd_intf_net [get_bd_intf_pins axi_interconnect_0/M01_AXI] \
                    [get_bd_intf_pins axi_dma_0/S_AXI_LITE]

# 1f. Connect DMA M_AXI_MM2S (AXI4) to PS7 HP0 (AXI3).
#     Direct connection is incompatible (AXI4 vs AXI3). Use BD automation
#     to auto-insert axi_protocol_converter and handle clock/reset wiring.
apply_bd_automation \
    -rule xilinx.com:bd_rule:axi4 \
    -config {Master "/axi_dma_0/M_AXI_MM2S" Clk "/clk_wiz_0/clk_out2"} \
    [get_bd_intf_pins processing_system7_0/S_AXI_HP0]

# 1g. Make DMA MM2S AXI-Stream output an external port
#     Auto-named M_AXIS_MM2S_0; rename to "dma_mm2s" for clean wrapper ports
make_bd_intf_pins_external [get_bd_intf_pins axi_dma_0/M_AXIS_MM2S]
set_property name dma_mm2s [get_bd_intf_ports M_AXIS_MM2S_0]

# 1h. Address assignment
#     DMA S_AXI_LITE at 0x40400000, 64K range (GP0 interconnect M01)
assign_bd_address [get_bd_addr_segs {axi_dma_0/S_AXI_LITE/Reg}]
set_property offset 0x40400000 \
    [get_bd_addr_segs {processing_system7_0/Data/SEG_axi_dma_0_Reg}]
set_property range 64K \
    [get_bd_addr_segs {processing_system7_0/Data/SEG_axi_dma_0_Reg}]

#     HP0 DDR address space: handled automatically by apply_bd_automation above.

# 1i. Validate and save
puts "  Validating block design..."
validate_bd_design
save_bd_design
puts "=== Phase 07: Block design saved with AXI DMA ==="

# ============================================================================
# Step 2: Generate output products and re-create wrapper
# ============================================================================
puts "=== Phase 07: Generating BD output products ==="
generate_target all [get_files $bd_file]

# Re-create system_wrapper (updated to include dma_mm2s ports)
set wrapper_file [make_wrapper -files [get_files $bd_file] -top]
import_files -force -norecurse $wrapper_file
set_property TOP system_wrapper [get_filesets sources_1]

# ============================================================================
# Step 3: Add Phase 07 RTL source files
# ============================================================================
puts "=== Phase 07: Adding RTL source files ==="

foreach rtl_file [list \
    "$rtl_dir/coeff_fifo.v" \
    "$rtl_dir/coeff_fifo_bank.v" \
] {
    if {[file exists $rtl_file]} {
        if {[llength [get_files -quiet $rtl_file]] == 0} {
            add_files -norecurse $rtl_file
            puts "  Added: $rtl_file"
        } else {
            puts "  Already in project: $rtl_file"
        }
    } else {
        error "RTL file not found: $rtl_file"
    }
}

# Refresh ufis_na_top.v (v5.0 with coeff_fifo_bank integration)
set top_rtl "$rtl_dir/ufis_na_top.v"
if {[llength [get_files -quiet $top_rtl]] == 0} {
    add_files -norecurse $top_rtl
    puts "  Added: $top_rtl"
} else {
    import_files -force $top_rtl
    puts "  Refreshed: $top_rtl"
}

set_property TOP ufis_na_top [current_fileset]

# ============================================================================
# Step 4: Synthesis
# ============================================================================
puts "=== Phase 07: Running synthesis ==="
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "Synthesis failed!"
}
puts "=== Phase 07: Synthesis complete ==="
open_run synth_1

# ============================================================================
# Step 5: Post-synthesis reports -- BRAM and DSP check
# ============================================================================
report_utilization -file "$report_dir/phase07_utilization_synth.rpt"

set bram_count [llength [get_cells -hier -filter {REF_NAME =~ RAMB36*}]]
set dsp_count  [llength [get_cells -hier -filter {REF_NAME =~ DSP48*}]]

puts ""
puts "=== Phase 07 CHECK: Resource usage (post-synthesis) ==="
puts "  BRAM36 cells: $bram_count (expect ~4 for 4 x coeff_fifo)"
puts "  DSP48 cells:  $dsp_count  (expect 0 for evaluator paths)"
if {$bram_count < 4} {
    puts "  WARNING: Expected at least 4 BRAM36 for 4 FIFOs, got $bram_count"
}
puts ""

# ============================================================================
# Step 6: Implementation + bitstream
# ============================================================================
puts "=== Phase 07: Running implementation ==="
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "Implementation failed!"
}
puts "=== Phase 07: Implementation complete ==="
open_run impl_1

# ============================================================================
# Step 7: Post-implementation reports
# ============================================================================
report_timing_summary  -file "$report_dir/phase07_timing.rpt"
report_utilization     -file "$report_dir/phase07_utilization_impl.rpt"
report_cdc             -file "$report_dir/phase07_cdc.rpt"

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "=== Phase 07: WNS = $wns ns ==="
if {$wns < 0} {
    puts "WARNING: Timing violation! WNS = $wns ns"
} else {
    puts "Timing OK: WNS = $wns ns"
}

# ============================================================================
# Step 8: Copy bitstream
# ============================================================================
set bs_src  [get_property DIRECTORY [get_runs impl_1]]
set bs_file [glob -nocomplain "$bs_src/*.bit"]
if {[llength $bs_file] > 0} {
    set bs_target "$bs_dir/ufis_na_phase07.bit"
    file copy -force [lindex $bs_file 0] $bs_target
    puts "=== Phase 07: Bitstream copied to $bs_target ==="
} else {
    puts "WARNING: No .bit file found in $bs_src"
}

puts ""
puts "============================================================"
puts "Phase 07 Implementation Summary"
puts "Author: Nils_Achermann"
puts "Modules: coeff_fifo (xpm_fifo_async), coeff_fifo_bank (4-ch)"
puts "BD:      AXI DMA at 0x40400000, HP0 DDR access"
puts "WNS:     $wns ns"
puts "BRAM:    $bram_count (expect >=4)"
puts "DSP48:   $dsp_count"
puts "Bitstream: $bs_dir/ufis_na_phase07.bit"
puts ""
puts "Next steps:"
puts "  1. python3 tools/bit_to_bin.py \\"
puts "       fpga/bitstreams/phase07/ufis_na_phase07.bit \\"
puts "       fpga/bitstreams/phase07/ufis_na_phase07.bin"
puts "  2. nc -w 15 192.168.2.50 5001 < fpga/bitstreams/phase07/ufis_na_phase07.bin"
puts "  3. Verify FPGA state=operating, MAGIC/VERSION, FIFO status regs"
puts "  4. Test DMA: write to 0x40400000 DMA registers, fill FIFOs"
puts "============================================================"
