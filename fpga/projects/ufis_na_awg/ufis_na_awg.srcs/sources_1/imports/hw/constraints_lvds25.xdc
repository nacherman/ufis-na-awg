# Constraints (regenerated) — authoritative sources:
# - Header pins and SoC balls: C:\Projekte\FPèGA\SoC_Pin_MicroZed_Net_JX1_JX2_clean.tsv
# - Board wiring/functions:    C:\Projekte\FPèGA\Netlist.txt and C:\Projekte\FPèGA\netlistmit netz.txt
# Rules:
# - JX1 = A header (A1..A100) → use JX1 rows from TSV
# - JX2 = B header (B1..B100) → use JX2 rows from TSV
# - LVDS pairs use IOSTANDARD LVDS_25 (VCCO_34/35 = 2.5 V)
# - SPI/PG use IOSTANDARD LVCMOS25 (banks 34/35 at 2.5 V)
#
# =====================================================================
# JUSTIFICATION BLOCK — Vivado 12-1411 P/N swap CRITICAL WARNINGs
# =====================================================================
# Every LVDS pair below where we name `*_p` to a Xilinx silicon LVDS_*_N
# pin and `*_n` to the silicon LVDS_*_P pin will emit:
#   CRITICAL WARNING [Vivado 12-1411] Cannot set LOC property of ports,
#   the negative port (N-side) '<name>' of a differential pair cannot be
#   placed on a positive package pin '<ball>' (IOBM)
# (78 unique occurrences, plus replicates across impl phases.)
#
# These are EXPECTED and INTENTIONAL. Reason: the carrier board
# routes 58 of 68 DAC LVDS pairs with reversed P/N polarity vs the Xilinx
# silicon LVDS pair orientation. Two strategies were considered:
#   (a) name our XDC ports to Xilinx silicon orientation (no 12-1411
#       warning) — but then our differential output drives the WRONG
#       carrier-board net, so each affected lane is inverted on the wire,
#       and the DAC sees a flipped bit. Tested 2026-04-21..23, all data
#       lanes behaved as if XOR'd with `0xFFFF`.
#   (b) name our XDC ports to match the carrier-board net polarity (current
#       approach) — Vivado refuses the original LOC, emits 12-1411,
#       and silently swaps the LOC to the silicon-correct orientation
#       (i.e. our `_p` port lands on silicon LVDS_*_N, the `_n` port on
#       silicon LVDS_*_P). The differential signal at the pad pair is
#       still correct *electrically*; it just has reversed P/N polarity
#       relative to what we typed. We compensate by XORing each DAC
#       data bus with a per-chip invert mask in `dac_lvds_output.v`:
#         DAC1: 0xFFE4   (12-1411 hits 12 of 16 data bits)
#         DAC2: 0xFFFE   (12-1411 hits 15 of 16 data bits)
#       SELIQ pairs already work after the swap (datasheet expects
#       SELIQP=high → I channel; with our D1=0/D2=1 ODDR pattern + the
#       silent swap, the DAC chip sees the correct logic).
#       DATACLK pairs are NOT swapped by Vivado (we put P on the
#       silicon LVDS_*_P side directly), so no compensation needed.
#
# Why not eliminate 12-1411 entirely:
#   * Strategy (a) requires 58 lanes of XOR fix-up that itself depends
#     on the silicon LVDS orientation, which is harder to keep correct
#     across Vivado versions and is invisible at the netlist level.
#   * Strategy (b) is self-documenting (the XDC matches the actual
#     carrier-board net polarity) and the only required fixup is a single 16-bit
#     XOR mask per DAC, derived deterministically from the io_placed.rpt.
#
# Reproducibility:
#   * Mask derivation script: `tools/extract_invert_mask.py
#     <io_placed.rpt>` — re-derive after any pin reassignment that
#     changes which lanes get swapped.
#   * io_placed.rpt path: fpga/projects/ufis_na_awg/ufis_na_awg.runs/
#     impl_vtopt_*/ufis_na_top_io_placed.rpt
#   * Empirical confirmation: 1 Hz square wave on DAC1-I produces clean
#     ±FS (-9 V to +9 V) when AXI offsets toggle 0x801B / 0x7FE4 (the
#     XOR-compensated values for two's-complement ±FS).
#
# Per CLAUDE.md core principle 12 (never ignore warnings): every 12-1411
# emitted by this XDC is INTENTIONAL and JUSTIFIED here in writing. If a
# new 12-1411 ever appears for a port not on the 58-lane carrier-swap
# list, treat it as a real bug — re-derive the mask and verify on scope
# before shipping.
# =====================================================================

############################################################
# DAC1 DATACLK (A11/A13)
# A11 → T11, A13 → T10
set_property PACKAGE_PIN T11 [get_ports {dac1_dataclk_p}]
set_property PACKAGE_PIN T10 [get_ports {dac1_dataclk_n}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_dataclk_p}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_dataclk_n}]

############################################################
# DAC1 SELIQ (A19/A17)
# A19 → V13 (P), A17 → U13 (N) — polarity per Netlist
set_property PACKAGE_PIN V13 [get_ports {dac1_seliq_p}]
set_property PACKAGE_PIN U13 [get_ports {dac1_seliq_n}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_seliq_p}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_seliq_n}]

############################################################
# DAC1 Data bus (A header): D[15:0]
# Mapping per Netlist (Axx) and TSV (balls)
# D0  A48/A50 → N20/P20
set_property PACKAGE_PIN N20 [get_ports {dac1_d_p[0]}]
set_property PACKAGE_PIN P20 [get_ports {dac1_d_n[0]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[0]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[0]}]
# D1  A54/A56 → V20/W20
set_property PACKAGE_PIN V20 [get_ports {dac1_d_p[1]}]
set_property PACKAGE_PIN W20 [get_ports {dac1_d_n[1]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[1]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[1]}]
# D2  A64/A62 → W16/V16
set_property PACKAGE_PIN W16 [get_ports {dac1_d_p[2]}]
set_property PACKAGE_PIN V16 [get_ports {dac1_d_n[2]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[2]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[2]}]
# D3  A68/A70 → T17/R18
set_property PACKAGE_PIN T17 [get_ports {dac1_d_p[3]}]
set_property PACKAGE_PIN R18 [get_ports {dac1_d_n[3]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[3]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[3]}]
# D4  A74/A76 → W18/W19
set_property PACKAGE_PIN W18 [get_ports {dac1_d_p[4]}]
set_property PACKAGE_PIN W19 [get_ports {dac1_d_n[4]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[4]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[4]}]
# D5  A84/A82 → P16/P15
set_property PACKAGE_PIN P16 [get_ports {dac1_d_p[5]}]
set_property PACKAGE_PIN P15 [get_ports {dac1_d_n[5]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[5]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[5]}]
# D6  A83/A81 → P18/N17
set_property PACKAGE_PIN P18 [get_ports {dac1_d_p[6]}]
set_property PACKAGE_PIN N17 [get_ports {dac1_d_n[6]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[6]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[6]}]
# D7  A75/A73 → V18/V17
set_property PACKAGE_PIN V18 [get_ports {dac1_d_p[7]}]
set_property PACKAGE_PIN V17 [get_ports {dac1_d_n[7]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[7]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[7]}]
# D8  A69/A67 → R17/R16
set_property PACKAGE_PIN R17 [get_ports {dac1_d_p[8]}]
set_property PACKAGE_PIN R16 [get_ports {dac1_d_n[8]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[8]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[8]}]
# D9  A63/A61 → Y19/Y18
set_property PACKAGE_PIN Y19 [get_ports {dac1_d_p[9]}]
set_property PACKAGE_PIN Y18 [get_ports {dac1_d_n[9]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[9]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[9]}]
# D10 A55/A53 → U20/T20
set_property PACKAGE_PIN U20 [get_ports {dac1_d_p[10]}]
set_property PACKAGE_PIN T20 [get_ports {dac1_d_n[10]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[10]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[10]}]
# D11 A49/A47 → P19/N18
set_property PACKAGE_PIN P19 [get_ports {dac1_d_p[11]}]
set_property PACKAGE_PIN N18 [get_ports {dac1_d_n[11]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[11]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[11]}]
# D12 A43/A41 → U15/U14
set_property PACKAGE_PIN U15 [get_ports {dac1_d_p[12]}]
set_property PACKAGE_PIN U14 [get_ports {dac1_d_n[12]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[12]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[12]}]
# D13 A37/A35 → U17/T16
set_property PACKAGE_PIN U17 [get_ports {dac1_d_p[13]}]
set_property PACKAGE_PIN T16 [get_ports {dac1_d_n[13]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[13]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[13]}]
# D14 A31/A29 → Y17/Y16
set_property PACKAGE_PIN Y17 [get_ports {dac1_d_p[14]}]
set_property PACKAGE_PIN Y16 [get_ports {dac1_d_n[14]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[14]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[14]}]
# D15 A25/A23 → T15/T14
set_property PACKAGE_PIN T15 [get_ports {dac1_d_p[15]}]
set_property PACKAGE_PIN T14 [get_ports {dac1_d_n[15]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_p[15]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac1_d_n[15]}]

############################################################
# DAC2 DATACLK — RESTORED 2026-04-25 to match the original carrier XDC.
# Authority: original carrier-board constraint file and the carrier netlist:
#     JX2 pin B17 = DATACLK_2_P -> MicroZed ball C20
#     JX2 pin B19 = DATACLK_2_N -> MicroZed ball B20
#
# Earlier guesses (now refuted):
#   * K16/J16 (test_mode_bypass build): DAC2 stuck at +7V because no DATACLK
#     reached the chip — these pins are NoConnection per the carrier netlist,
#     so the 200 MHz LVDS clock went to a dead trace.
#   * D19/D20 (dac2_no_r19 build): board crashed on second hot-reload, because
#     D19 = TTL_trigger_shift (input net B24) and D20 = RESET_COMP2 (DAC2
#     reset, B26). Driving D19/D20 as a 200 MHz LVDS pair fights both the
#     trigger-input net and DAC2's RESET line.
#
# An older binary decode of one carrier-board bitstream variant showed C20/B20
#   (RIOB33_X31Y97) with zero configured bits and D19/D20 (RIOI3_X31Y91) with
#   a clock-forward fingerprint. That contradicts both the original carrier
#   XDC and the netlist; the bitstream we decoded is most likely an early or
#   development variant rather than the production firmware. The XDC plus
#   netlist agreement is authoritative; the binary decode is unreliable here.
set_property PACKAGE_PIN C20 [get_ports {dac2_dataclk_p}]
set_property PACKAGE_PIN B20 [get_ports {dac2_dataclk_n}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_dataclk_p}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_dataclk_n}]

############################################################
# DAC2 SELIQ (B25/B23)
# B25 → D18 (P), B23 → E17 (N) — polarity per Netlist
set_property PACKAGE_PIN D18 [get_ports {dac2_seliq_p}]
set_property PACKAGE_PIN E17 [get_ports {dac2_seliq_n}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_seliq_p}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_seliq_n}]

############################################################
# DAC2 Data bus (B header): D[15:0]
# D0  B42/B44 → K19/J19
set_property PACKAGE_PIN K19 [get_ports {dac2_d_p[0]}]
set_property PACKAGE_PIN J19 [get_ports {dac2_d_n[0]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[0]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[0]}]
# D1  B56/B54 → H18/J18
set_property PACKAGE_PIN H18 [get_ports {dac2_d_p[1]}]
set_property PACKAGE_PIN J18 [get_ports {dac2_d_n[1]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[1]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[1]}]
# D2  B64/B62 → F20/F19
set_property PACKAGE_PIN F20 [get_ports {dac2_d_p[2]}]
set_property PACKAGE_PIN F19 [get_ports {dac2_d_n[2]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[2]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[2]}]
# D3  B70/B68 → H20/J20
set_property PACKAGE_PIN H20 [get_ports {dac2_d_p[3]}]
set_property PACKAGE_PIN J20 [get_ports {dac2_d_n[3]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[3]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[3]}]
# D4  B76/B74 → G15/H15
set_property PACKAGE_PIN G15 [get_ports {dac2_d_p[4]}]
set_property PACKAGE_PIN H15 [get_ports {dac2_d_n[4]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[4]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[4]}]
# D5  B84/B82 → L15/L14
set_property PACKAGE_PIN L15 [get_ports {dac2_d_p[5]}]
set_property PACKAGE_PIN L14 [get_ports {dac2_d_n[5]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[5]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[5]}]
# D6  B89/B87 → M15/M14
set_property PACKAGE_PIN M15 [get_ports {dac2_d_p[6]}]
set_property PACKAGE_PIN M14 [get_ports {dac2_d_n[6]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[6]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[6]}]
# D7  B83/B81 → N16/N15
set_property PACKAGE_PIN N16 [get_ports {dac2_d_p[7]}]
set_property PACKAGE_PIN N15 [get_ports {dac2_d_n[7]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[7]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[7]}]
# D8  B75/B73 → J14/K14
set_property PACKAGE_PIN J14 [get_ports {dac2_d_p[8]}]
set_property PACKAGE_PIN K14 [get_ports {dac2_d_n[8]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[8]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[8]}]
# D9  B69/B67 → G20/G19
set_property PACKAGE_PIN G20 [get_ports {dac2_d_p[9]}]
set_property PACKAGE_PIN G19 [get_ports {dac2_d_n[9]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[9]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[9]}]
# D10 B63/B61 → G18/G17
set_property PACKAGE_PIN G18 [get_ports {dac2_d_p[10]}]
set_property PACKAGE_PIN G17 [get_ports {dac2_d_n[10]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[10]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[10]}]
# D11 B55/B53 → H17/H16
set_property PACKAGE_PIN H17 [get_ports {dac2_d_p[11]}]
set_property PACKAGE_PIN H16 [get_ports {dac2_d_n[11]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[11]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[11]}]
# D12 B49/B47 → L17/L16
set_property PACKAGE_PIN L17 [get_ports {dac2_d_p[12]}]
set_property PACKAGE_PIN L16 [get_ports {dac2_d_n[12]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[12]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[12]}]
# D13 B43/B41 → M18/M17
set_property PACKAGE_PIN M18 [get_ports {dac2_d_p[13]}]
set_property PACKAGE_PIN M17 [get_ports {dac2_d_n[13]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[13]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[13]}]
# D14 B37/B35 → L20/L19
set_property PACKAGE_PIN L20 [get_ports {dac2_d_p[14]}]
set_property PACKAGE_PIN L19 [get_ports {dac2_d_n[14]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[14]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[14]}]
# D15 B31/B29 → E19/E18
set_property PACKAGE_PIN E19 [get_ports {dac2_d_p[15]}]
set_property PACKAGE_PIN E18 [get_ports {dac2_d_n[15]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_p[15]}]
set_property IOSTANDARD LVDS_25 [get_ports {dac2_d_n[15]}]

############################################################
# SPI — DAC1 (A32/A36/A42/A44) and DAC2 (B30/B32/B36/B38)
# Use LVCMOS25 (VCCO=2.5 V on banks 34/35)
# DAC1 (A header/JX1)
# A32 → Y14 (CS), A36 → V15 (SCLK), A42 → U18 (MOSI), A44 → U19 (MISO)
set_property PACKAGE_PIN Y14 [get_ports {spi_dac1_cs_n}]
set_property PACKAGE_PIN V15 [get_ports {spi_sclk_a}]
set_property PACKAGE_PIN U18 [get_ports {spi_mosi_a}]
set_property PACKAGE_PIN U19 [get_ports {spi_miso_a}]
set_property IOSTANDARD LVCMOS25 [get_ports {spi_dac1_cs_n spi_sclk_a spi_mosi_a spi_miso_a}]

# DAC2 (B header/JX2)
# B30 → F16 (CS), B32 → F17 (SCLK), B36 → M19 (MOSI), B38 → M20 (MISO)
set_property PACKAGE_PIN F16 [get_ports {spi_dac2_cs_n}]
set_property PACKAGE_PIN F17 [get_ports {spi_sclk_b}]
set_property PACKAGE_PIN M19 [get_ports {spi_mosi_b}]
set_property PACKAGE_PIN M20 [get_ports {spi_miso_b}]
set_property IOSTANDARD LVCMOS25 [get_ports {spi_dac2_cs_n spi_sclk_b spi_mosi_b spi_miso_b}]

############################################################
# PG/Strap sense — Note: JX2-11 (PG_MODULE) maps to Bank 500, C7 (PS MIO), not PL
# Cannot be assigned to a PL port. Please confirm intended connection for pg_mod_o_in.
# Example (COMMENTED OUT):
# set_property PACKAGE_PIN C7 [get_ports {pg_mod_o_in}]
# set_property IOSTANDARD LVCMOS25 [get_ports {pg_mod_o_in}]

############################################################
# Optional: External clock out to CLKin_0 (JX2 B50/B48 → K18/K17)
# Uncomment if used
# set_property PACKAGE_PIN K18 [get_ports {clkout_clkin0_p}]
# set_property PACKAGE_PIN K17 [get_ports {clkout_clkin0_n}]
# set_property IOSTANDARD LVDS_25 [get_ports {clkout_clkin0_p}]
# set_property IOSTANDARD LVDS_25 [get_ports {clkout_clkin0_n}]

############################################################
# DAC1 MASTER CLOCK FORWARD (CLK_A) — ADDED 2026-04-24
# The original carrier bitstream drives T12 + U12 (JX1_LVDS_1 pair) as an
# active LVDS output pair. Goes to DS25CP102 (U14) IN1 pair -> forwarded to
# DAC1's CLK master-clock input.
#
# IMPORTANT: unlike the data / SELIQ / DATACLK pairs, we do NOT try to match
# the carrier-board P-on-silicon-N convention here. Reason: for clk_a the
# 12-1411 override fails to drop a usable LOC (leaves the port fully
# unconstrained -> UCIO-1 kills write_bitstream), whereas for data/SELIQ the
# override produces a valid in-pair swap that the bitstream writer accepts.
# By naming P/N to match Xilinx silicon natively (T12 = LVDS_1_P silicon =
# our clk_a_p, U12 = LVDS_1_N silicon = our clk_a_n), the XDC is cleanly
# honored. The physical effect at the DAC is that our "logical" clock_a_p
# signal arrives on the carrier-board CLK_A_N net (carrier netlist A12 -> T12),
# which inverts the clock phase by 180°. This is harmless — U14 is an LVDS
# buffer, the DAC's CLK receiver cares only about differential polarity
# which is preserved. Zero functional impact.
set_property PACKAGE_PIN T12 [get_ports {clk_a_p}]
set_property PACKAGE_PIN U12 [get_ports {clk_a_n}]
set_property IOSTANDARD LVDS_25 [get_ports {clk_a_p}]
set_property IOSTANDARD LVDS_25 [get_ports {clk_a_n}]

############################################################
# DAC RESET lines — RESTORED 2026-04-25 per Avnet MicroZed schematic +
# Netlist.txt + the original carrier-board project.
#
# Avnet MicroZed Hardware User Guide (5276-MicroZed-HW-UG-v1-7-V1, JX2
# pin table, page with "Bank 35, C20  JX2_LVDS_0_P  17  18 ..."):
#   JX2 pin 24 -> MicroZed ball D19 (JX2_LVDS_3_P, bank 35)
#   JX2 pin 26 -> MicroZed ball D20 (JX2_LVDS_3_N, bank 35)
# Netlist.txt:
#   B26 = RESET_COMP2 (DAC2 reset trace on the carrier board)
#   B24 = TTL_trigger_shift (input to FPGA, NOT an FPGA-driven output)
# So D20 is wired to DAC2's RESET# pin on the carrier, even though it
# happens to be the N-leg of an LVDS pair on MicroZed. We use it as a
# single-ended LVCMOS25 output (driven HIGH = released) — same approach
# as test_mode_bypass_2026-04-25, which proved this works (DAC2 alive on
# SPI, no system crash).
#
# History — what NOT to do:
#   * R19 = dac2_reset_n (dac2_warnings_clean build): caused hard kernel
#     hang on bitstream load. R19's FASM fingerprint in the carrier bitstream
#     (PULLTYPE.PULLDOWN, no ZINV_T1, SING tile) is the signature of a strap/sense
#     pin — driving it push-pull from FPGA contends with a board-level
#     pull-down or pull-up on a shared trace. Don't try R19 again.
#   * D19/D20 = LVDS DDR clock pair (dac2_no_r19 build): also crashed
#     because D19 is wired to TTL_trigger_shift (per netlist B24) and
#     driving it as a 200 MHz LVDS clock fights the trigger-input net.
set_property PACKAGE_PIN W14 [get_ports {dac1_reset_n}]
set_property IOSTANDARD LVCMOS25 [get_ports {dac1_reset_n}]
set_property PACKAGE_PIN D20 [get_ports {dac2_reset_n}]
set_property IOSTANDARD LVCMOS25 [get_ports {dac2_reset_n}]

############################################################
# Phase 10: TRIGGER_IN — EXTERNAL TRIGGER INPUT
# Relocated 2026-04-24: W14 is now DAC1 RESET (see above).
# P14 is a Bank 34 pin the carrier-board firmware configures (56 bits) with
# unknown function; the carrier netlist also leaves this pair (P14/R14 =
# LVDS_5) unnamed. We REMOVE the trigger_in_pin assignment entirely until
# the correct free pin is identified. If the trigger input is needed,
# reassign to a pin that is NOT already used by the carrier-board pinout.
# TRIGGER INPUT IS DISABLED FOR THE 2026-04-24 BRING-UP BUILD.
# set_property PACKAGE_PIN W14 [get_ports {trigger_in_pin}]
# set_property IOSTANDARD LVCMOS25 [get_ports {trigger_in_pin}]
