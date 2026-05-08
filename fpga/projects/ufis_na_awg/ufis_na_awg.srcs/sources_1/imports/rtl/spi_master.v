//============================================================================
// Project:  UFIS_NA AWG System
// File:     spi_master.v
// Author:   Nils_Achermann
// Date:     2026-03-17
// Version:  1.2
//
// Description:
//   SPI Master for MAX5898 DAC Initialization — Phase 03.
//   Implements SPI Mode 0 (CPOL=0, CPHA=0), MSB-first, 16-bit transactions
//   (8-bit register address + 8-bit data value).
//   Two independent chip-selects for DAC A (Bank 34) and DAC B (Bank 35).
//   SPI clock frequency = clk / (2 * CLK_DIV), default 2.5 MHz from 100 MHz.
//   v1.1: Fixed CLK_DIV default (20 for 2.5 MHz), added start-latch busy guard.
//   v1.2: Port names aligned to authoritative XDC (constraints_lvds25.xdc).
//         spi_clk_a   → spi_sclk_a,   spi_clk_b   → spi_sclk_b
//         spi_cs_a    → spi_dac1_cs_n, spi_cs_b   → spi_dac2_cs_n
//         Added spi_miso_a / spi_miso_b input ports (unused in Phase 03, reserved
//         for readback in Phase 04).
//
//   State Machine:
//     S_IDLE    → Wait for start pulse
//     S_CS_LOW  → Assert CS and wait 1 SPI half-period setup time
//     S_SHIFT   → Shift out 16 bits MSB-first (toggle SPI_CLK each CLK_DIV cycles)
//     S_CS_HIGH → Deassert CS and wait 1 SPI half-period hold time
//     S_DONE    → Pulse done, return to idle
//
//   AXI control interface (implemented in Phase 04):
//     Registers: SPI_DATA[15:0] = {tx_addr[7:0], tx_data[7:0]}
//                SPI_CTRL[1:0]  = {dac_select, start}
//                SPI_STATUS[1:0]= {done, busy}
//
//   Pin mapping (LVCMOS25, single-ended) — from constraints_lvds25.xdc:
//     DAC A: spi_sclk_a   (V15), spi_mosi_a (U18), spi_miso_a (U19), spi_dac1_cs_n (Y14)
//     DAC B: spi_sclk_b   (F17), spi_mosi_b (M19), spi_miso_b (M20), spi_dac2_cs_n (F16)
//
//   Phase 02 LVDS pins V13/U13/U15 are SEPARATE signals (dac1_seliq_p/n, dac1_d_p[12]).
//   There is NO pin conflict with Phase 02.
//
// Verification:
//   See sim/tb_phase03_spi_master.v
//
// License:  Proprietary — All rights reserved
//============================================================================

`timescale 1ns / 1ps

module spi_master #(
    parameter CLK_DIV = 20   // SPI half-period = CLK_DIV system clock cycles
                             // 100 MHz / (2*20) = 2.5 MHz SPI clock (safe margin below 10 MHz max)
) (
    input  wire        clk,          // 100 MHz system clock
    input  wire        rst,          // Active-high synchronous reset

    // -----------------------------------------------------------------------
    // Control interface (connected to AXI registers in Phase 04)
    // -----------------------------------------------------------------------
    input  wire        start,        // One-cycle pulse: begin SPI transaction
    input  wire        dac_select,   // 0 = DAC A, 1 = DAC B
    input  wire [7:0]  tx_addr,      // Register address byte (MSB sent first)
    input  wire [7:0]  tx_data,      // Register data byte
    output reg         busy,         // High during entire transaction
    output reg         done,         // One-cycle pulse when transaction complete

    // -----------------------------------------------------------------------
    // SPI outputs — DAC A  (port names match constraints_lvds25.xdc exactly)
    // -----------------------------------------------------------------------
    output reg         spi_sclk_a,     // SPI clock to DAC A  — PIN V15, Bank 34
    output reg         spi_mosi_a,     // MOSI to DAC A       — PIN U18, Bank 34
    input  wire        spi_miso_a,     // MISO from DAC A     — PIN U19, Bank 34 (reserved Phase 04)
    output reg         spi_dac1_cs_n,  // CS to DAC A         — PIN Y14, Bank 34, active LOW

    // -----------------------------------------------------------------------
    // SPI outputs — DAC B  (port names match constraints_lvds25.xdc exactly)
    // -----------------------------------------------------------------------
    output reg         spi_sclk_b,     // SPI clock to DAC B  — PIN F17, Bank 35
    output reg         spi_mosi_b,     // MOSI to DAC B       — PIN M19, Bank 35
    input  wire        spi_miso_b,     // MISO from DAC B     — PIN M20, Bank 35 (reserved Phase 04)
    output reg         spi_dac2_cs_n,  // CS to DAC B         — PIN F16, Bank 35, active LOW

    // -----------------------------------------------------------------------
    // Debug (readable via AXI in Phase 04)
    // -----------------------------------------------------------------------
    output wire [4:0]  debug_bit_count,  // Current bit index (0=MSB..15=LSB)
    output wire [2:0]  debug_state,      // Current FSM state

    // -----------------------------------------------------------------------
    // Readback data — captured MISO during bit positions 8..15 of the
    // 16-bit transaction.  For MAX5898 SPI reads (addr[7]=1), the data byte
    // is shifted into DOUT (our MISO input) on SCLK rising edges after the
    // address byte.  We latch 8 bits here; software reads SPI_RX_DATA after
    // the transaction DONE flag.
    // -----------------------------------------------------------------------
    output reg  [7:0]  rx_data
);

    // =========================================================================
    // State encoding
    // =========================================================================
    localparam S_IDLE    = 3'd0;
    localparam S_CS_LOW  = 3'd1;   // CS asserted; wait setup time
    localparam S_SHIFT   = 3'd2;   // Shifting 16 bits MSB-first
    localparam S_CS_HIGH = 3'd3;   // CS deasserted; hold time
    localparam S_DONE    = 3'd4;   // Pulse done, return to idle

    // =========================================================================
    // Internal registers
    // =========================================================================
    reg  [2:0]  state;
    reg  [15:0] shift_reg;          // {tx_addr[7:0], tx_data[7:0]}
    reg  [4:0]  bit_count;          // Counts 0..15 (16 bits total)
    reg  [7:0]  clk_div_cnt;        // Clock divider counter (counts 0..CLK_DIV-1)
    reg         dac_sel_lat;        // Latched dac_select at transaction start
    reg         start_lat;          // Latched start pulse (one-cycle capture)

    assign debug_bit_count = bit_count;
    assign debug_state     = state;

    // =========================================================================
    // Main FSM — synchronous, fully registered outputs
    // SPI Mode 0: CPOL=0 (clock idle LOW), CPHA=0 (data sampled on RISING edge)
    //   → Data must be set up BEFORE rising edge (set on falling edge)
    //   → We drive MOSI from shift_reg[15] (MSB) before asserting CLK high
    // =========================================================================
    always @(posedge clk) begin
        if (rst) begin
            state       <= S_IDLE;
            busy        <= 1'b0;
            done        <= 1'b0;
            spi_dac1_cs_n <= 1'b1;       // CS inactive (high)
            spi_dac2_cs_n <= 1'b1;
            spi_sclk_a    <= 1'b0;       // CPOL=0: idle low
            spi_sclk_b    <= 1'b0;
            spi_mosi_a    <= 1'b0;
            spi_mosi_b    <= 1'b0;
            shift_reg   <= 16'h0000;
            bit_count   <= 5'd0;
            clk_div_cnt <= 8'd0;
            dac_sel_lat <= 1'b0;
            start_lat   <= 1'b0;
            rx_data     <= 8'h00;
        end else begin
            // Default: clear single-cycle pulse
            done <= 1'b0;

            case (state)
                // ---------------------------------------------------------------
                // S_IDLE: Wait for start pulse
                // Hardware interlock: ignore start if busy (prevents shift-reg corruption)
                // Latch start pulse for one cycle to prevent race conditions
                // ---------------------------------------------------------------
                S_IDLE: begin
                    // Capture start pulse only when not busy
                    if (start && !busy) begin
                        start_lat <= 1'b1;
                    end

                    // Process latched start (single-cycle action)
                    if (start_lat) begin
                        start_lat   <= 1'b0;         // Clear latch
                        // Latch transaction parameters
                        shift_reg   <= {tx_addr, tx_data};
                        dac_sel_lat <= dac_select;
                        bit_count   <= 5'd0;
                        clk_div_cnt <= 8'd0;
                        busy        <= 1'b1;

                        // Assert CS for selected DAC
                        if (!dac_select) begin
                            spi_dac1_cs_n <= 1'b0;
                        end else begin
                            spi_dac2_cs_n <= 1'b0;
                        end

                        state <= S_CS_LOW;
                    end
                end

                // ---------------------------------------------------------------
                // S_CS_LOW: Wait CLK_DIV cycles (CS setup time) then load first bit
                // CS setup time ≥ 1/2 SPI period = CLK_DIV system cycles
                // ---------------------------------------------------------------
                S_CS_LOW: begin
                    clk_div_cnt <= clk_div_cnt + 8'd1;
                    if (clk_div_cnt == CLK_DIV - 1) begin
                        clk_div_cnt <= 8'd0;
                        // Present MSB on MOSI before first rising edge
                        if (!dac_sel_lat) begin
                            spi_mosi_a <= shift_reg[15];
                        end else begin
                            spi_mosi_b <= shift_reg[15];
                        end
                        state <= S_SHIFT;
                    end
                end

                // ---------------------------------------------------------------
                // S_SHIFT: Toggle SPI_CLK every CLK_DIV system cycles
                //   Half-period 0..CLK_DIV-1: CLK=0, MOSI = current bit (already set)
                //   At clk_div_cnt == CLK_DIV/2 - 1: raise CLK → slave samples MOSI
                //   At clk_div_cnt == CLK_DIV - 1: lower CLK, shift register, load next bit
                //   After 16 complete clock cycles → S_CS_HIGH
                // ---------------------------------------------------------------
                S_SHIFT: begin
                    clk_div_cnt <= clk_div_cnt + 8'd1;

                    // Rising edge: CLK goes HIGH (slave samples MOSI here — Mode 0).
                    if (clk_div_cnt == (CLK_DIV/2) - 1) begin
                        if (!dac_sel_lat) begin
                            spi_sclk_a <= 1'b1;
                        end else begin
                            spi_sclk_b <= 1'b1;
                        end
                    end

                    // Falling edge: CLK goes LOW, shift out next bit, advance counter.
                    // Sample MISO HERE (after the rising edge the DAC drove DOUT,
                    // before we lower SCLK): MAX5898 datasheet §"Serial Interface"
                    // says "DOUT is the serial data output for reading registers
                    // to facilitate easy debugging during development" — driven
                    // during a read, HiZ during a write (we only call this on reads).
                    // Sampling at falling-edge time gives full half-SCLK-period of
                    // setup between the DAC driving DOUT and our FF capturing it,
                    // avoiding the rising-edge race the NLM review flagged.
                    // Only capture during bit positions 8..15 (the data-byte window
                    // of the 16-bit transfer).
                    if (clk_div_cnt == CLK_DIV - 1) begin
                        clk_div_cnt <= 8'd0;

                        // Capture MISO now (current bit_count is the bit we just
                        // clocked out + the DAC's response bit that's about to be
                        // latched for this bit position).
                        if (bit_count >= 5'd8) begin
                            rx_data <= {rx_data[6:0], dac_sel_lat ? spi_miso_b : spi_miso_a};
                        end

                        // Lower CLK
                        if (!dac_sel_lat) begin
                            spi_sclk_a <= 1'b0;
                        end else begin
                            spi_sclk_b <= 1'b0;
                        end

                        // Shift register left (next bit to send)
                        shift_reg <= {shift_reg[14:0], 1'b0};
                        bit_count <= bit_count + 5'd1;

                        if (bit_count == 5'd15) begin
                            // All 16 bits sent — move to CS deassert
                            state <= S_CS_HIGH;
                        end else begin
                            // Load next bit on MOSI after falling edge (setup for next rising)
                            if (!dac_sel_lat) begin
                                spi_mosi_a <= shift_reg[14];
                            end else begin
                                spi_mosi_b <= shift_reg[14];
                            end
                        end
                    end
                end

                // ---------------------------------------------------------------
                // S_CS_HIGH: Deassert CS, wait CLK_DIV hold cycles
                // ---------------------------------------------------------------
                S_CS_HIGH: begin
                    spi_dac1_cs_n <= 1'b1;
                    spi_dac2_cs_n <= 1'b1;
                    spi_mosi_a    <= 1'b0;
                    spi_mosi_b    <= 1'b0;
                    clk_div_cnt <= clk_div_cnt + 8'd1;
                    if (clk_div_cnt == CLK_DIV - 1) begin
                        state <= S_DONE;
                    end
                end

                // ---------------------------------------------------------------
                // S_DONE: Pulse done, clear busy, return to idle
                // ---------------------------------------------------------------
                S_DONE: begin
                    done  <= 1'b1;
                    busy  <= 1'b0;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
