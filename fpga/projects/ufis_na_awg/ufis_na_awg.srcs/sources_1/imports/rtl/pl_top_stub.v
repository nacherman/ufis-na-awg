// PL top-level stub for MicroZed + dual MAX5898
// Ports per pl_top_ports.md. Outputs are tied to 0; inputs are unconnected.

module pl_top_stub (
    // DAC1 LVDS data
    output [15:0] dac1_d_p,
    output [15:0] dac1_d_n,
    // DAC2 LVDS data
    output [15:0] dac2_d_p,
    output [15:0] dac2_d_n,
    // Source-synchronous clocks
    output        dac1_dataclk_p,
    output        dac1_dataclk_n,
    output        dac2_dataclk_p,
    output        dac2_dataclk_n,
    // SELIQ strobes
    output        dac1_seliq_p,
    output        dac1_seliq_n,
    output        dac2_seliq_p,
    output        dac2_seliq_n,
    // Optional reference clock out to CLKin_0
    output        clkout_clkin0_p,
    output        clkout_clkin0_n,
    // SPI to DAC1 (A header / JX1)
    output        spi_dac1_cs_n,
    output        spi_sclk_a,
    output        spi_mosi_a,
    input         spi_miso_a,
    // SPI to DAC2 (B header / JX2)
    output        spi_dac2_cs_n,
    output        spi_sclk_b,
    output        spi_mosi_b,
    input         spi_miso_b,
    // Strap/PG sense
    input         pg_mod_o_in,

    // AXI4-Lite slave (internal control interface)
    input         s_axi_aclk,
    input         s_axi_aresetn,
    input  [31:0] s_axi_awaddr,
    input  [2:0]  s_axi_awprot,
    input         s_axi_awvalid,
    output        s_axi_awready,
    input  [31:0] s_axi_wdata,
    input  [3:0]  s_axi_wstrb,
    input         s_axi_wvalid,
    output        s_axi_wready,
    output [1:0]  s_axi_bresp,
    output        s_axi_bvalid,
    input         s_axi_bready,
    input  [31:0] s_axi_araddr,
    input  [2:0]  s_axi_arprot,
    input         s_axi_arvalid,
    output        s_axi_arready,
    output [31:0] s_axi_rdata,
    output [1:0]  s_axi_rresp,
    output        s_axi_rvalid,
    input         s_axi_rready
);

  // Tie all outputs low
  assign dac1_d_p        = 16'h0000;
  assign dac1_d_n        = 16'h0000;
  assign dac2_d_p        = 16'h0000;
  assign dac2_d_n        = 16'h0000;

  assign dac1_dataclk_p  = 1'b0;
  assign dac1_dataclk_n  = 1'b0;
  assign dac2_dataclk_p  = 1'b0;
  assign dac2_dataclk_n  = 1'b0;

  assign dac1_seliq_p    = 1'b0;
  assign dac1_seliq_n    = 1'b0;
  assign dac2_seliq_p    = 1'b0;
  assign dac2_seliq_n    = 1'b0;

  assign clkout_clkin0_p = 1'b0;
  assign clkout_clkin0_n = 1'b0;

  assign spi_dac1_cs_n   = 1'b0;
  assign spi_sclk_a      = 1'b0;
  assign spi_mosi_a      = 1'b0;

  assign spi_dac2_cs_n   = 1'b0;
  assign spi_sclk_b      = 1'b0;
  assign spi_mosi_b      = 1'b0;

  // AXI-Lite defaults (inactive)
  assign s_axi_awready   = 1'b0;
  assign s_axi_wready    = 1'b0;
  assign s_axi_bresp     = 2'b00;
  assign s_axi_bvalid    = 1'b0;
  assign s_axi_arready   = 1'b0;
  assign s_axi_rdata     = 32'h0000_0000;
  assign s_axi_rresp     = 2'b00;
  assign s_axi_rvalid    = 1'b0;

endmodule
