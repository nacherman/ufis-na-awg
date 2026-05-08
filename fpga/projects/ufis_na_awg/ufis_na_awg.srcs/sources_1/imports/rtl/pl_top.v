// Top-level PL logic for MicroZed + dual MAX5898
// - AXI-Lite register block per reg_map.md
// - Simple clock generator (100 MHz AXI clock -> 200 MHz DAC clock)
// - Forwarded DATACLK via ODDR, SELIQ toggling at DAC clock
// - Differential outputs via OBUFDS bank (dac*_d_p/n, dataclk, seliq)
// - SPI master in PL with optional handover to PS SPI0 via EMIO (PL prioritized)

`timescale 1ns/1ps

module pl_top (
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
    // External reference clock input CLKin_0
    input         clkin0_p,
    input         clkin0_n,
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

    // PS SPI0 via EMIO (internal nets from BD)
    input         ps_spi0_sclk_o,
    input         ps_spi0_mosi_o,
    input  [1:0]  ps_spi0_ss_o_n,
    output        ps_spi0_miso_i,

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

  // ------------------------------------------------------------
  // Clock generation: 100 MHz AXI clock -> 200 MHz DAC clock
  // ------------------------------------------------------------
  wire dac_clk_200;
  wire clk_locked;
  clk_100_to_200 u_clk (.clk_in_100(s_axi_aclk), .resetn(s_axi_aresetn), .clk_out_200(dac_clk_200), .locked(clk_locked));

  // ------------------------------------------------------------
  // AXI-Lite registers
  // ------------------------------------------------------------
  wire [31:0] clock_control;
  wire [15:0] dataclk_divider;
  wire [31:0] mode_shadow;
  wire [31:0] format_shadow;

  wire [31:0] nco_i_phase_inc, nco_i_amplitude, nco_i_dc_offset, nco_i_ctrl;
  wire [31:0] nco_q_phase_inc, nco_q_amplitude, nco_q_dc_offset, nco_q_ctrl;

  wire [31:0] dma_ctrl, dma_buf_a_addr, dma_buf_b_addr, dma_length;
  reg  [31:0] status_in;
  wire [7:0]  voltage_profile;
  wire [31:0] dac_gain, dac_offset;

  // optional spi helper wires
  wire [31:0] spi_ctrl;
  wire [15:0] spi_tx;
  wire  [7:0] spi_rx;
  wire        spi_busy;
  wire [15:0] lane_inv_a;
  wire [15:0] lane_inv_b;

  axi_lite_regs #(.VERSION(32'h0100_0001)) u_regs (
    .s_axi_aclk(s_axi_aclk), .s_axi_aresetn(s_axi_aresetn),
    .s_axi_awaddr(s_axi_awaddr[13:2]), .s_axi_awvalid(s_axi_awvalid), .s_axi_awready(s_axi_awready),
    .s_axi_wdata(s_axi_wdata), .s_axi_wstrb(s_axi_wstrb), .s_axi_wvalid(s_axi_wvalid), .s_axi_wready(s_axi_wready),
    .s_axi_bresp(s_axi_bresp), .s_axi_bvalid(s_axi_bvalid), .s_axi_bready(s_axi_bready),
    .s_axi_araddr(s_axi_araddr[13:2]), .s_axi_arvalid(s_axi_arvalid), .s_axi_arready(s_axi_arready),
    .s_axi_rdata(s_axi_rdata), .s_axi_rresp(s_axi_rresp), .s_axi_rvalid(s_axi_rvalid), .s_axi_rready(s_axi_rready),

    .clock_control(clock_control), .dataclk_divider(dataclk_divider), .mode_shadow(mode_shadow), .format_shadow(format_shadow),
    .nco_i_phase_inc(nco_i_phase_inc), .nco_i_amplitude(nco_i_amplitude), .nco_i_dc_offset(nco_i_dc_offset), .nco_i_ctrl(nco_i_ctrl),
    .nco_q_phase_inc(nco_q_phase_inc), .nco_q_amplitude(nco_q_amplitude), .nco_q_dc_offset(nco_q_dc_offset), .nco_q_ctrl(nco_q_ctrl),
    .dma_ctrl(dma_ctrl), .dma_buf_a_addr(dma_buf_a_addr), .dma_buf_b_addr(dma_buf_b_addr), .dma_length(dma_length),
    .status_in(status_in), .pg_mod_o_in(pg_mod_o_in), .voltage_profile(voltage_profile), .dac_gain(dac_gain), .dac_offset(dac_offset),
    .spi_ctrl(spi_ctrl), .spi_tx(spi_tx), .spi_rx(spi_rx), .spi_busy(spi_busy),
    .lane_inv_a(lane_inv_a), .lane_inv_b(lane_inv_b)
  );

  // ------------------------------------------------------------
  // Simple sample generator with programmable word rate
  // - DATACLK is always forwarded at src_clk
  // - SELIQ toggles only when wr_strobe asserts (word boundary)
  // ------------------------------------------------------------
  reg [15:0] i_sample, q_sample;  // current words
  reg        sel_iq;
  reg [15:0] div_cnt;
  wire       wr_strobe = (div_cnt == 16'd0);

  always @(posedge src_clk or negedge s_axi_aresetn) begin
    if (!s_axi_aresetn) begin
      sel_iq   <= 1'b0;
      i_sample <= 16'h0000;
      q_sample <= 16'h0000;
      div_cnt  <= 16'd0;
    end else begin
      // Divider: update at (dataclk_divider+1) cycles; 0 => every cycle
      if (div_cnt == 16'd0) div_cnt <= dataclk_divider; else div_cnt <= div_cnt - 16'd1;

      if (wr_strobe) begin
        sel_iq <= ~sel_iq;
        if (clock_control[0]) begin
          if (!sel_iq) i_sample <= i_sample + 16'sd1; else q_sample <= q_sample + 16'sd1;
        end
      end
    end
  end

  wire [15:0] active_word = sel_iq ? q_sample : i_sample;
  wire [15:0] dac1_word = active_word ^ lane_inv_a; // optional lane inversion
  wire [15:0] dac2_word = active_word ^ lane_inv_b;

  // Map word bits to 16 LVDS bit lanes via OBUFDS bus
  obufds_bus #(.WIDTH(16)) u_dac1_bus (.din(dac1_word), .dout_p(dac1_d_p), .dout_n(dac1_d_n));
  obufds_bus #(.WIDTH(16)) u_dac2_bus (.din(dac2_word), .dout_p(dac2_d_p), .dout_n(dac2_d_n));

  // ------------------------------------------------------------
  // Forwarded DATACLK via ODDR + OBUFDS
  // ------------------------------------------------------------
  wire dac1_clk_se, dac2_clk_se;
  // Selectable source clock: 0 = internal MMCM (200 MHz), 1 = external CLKin_0
  wire clkin0_buf;
  BUFG bufg_clkin0 (.I(clkin0_se), .O(clkin0_buf));
  wire src_clk = clock_control[4] ? clkin0_buf : dac_clk_200;

  ODDR #(.DDR_CLK_EDGE("SAME_EDGE")) oddr_dac1 (.C(src_clk), .CE(1'b1), .D1(1'b1), .D2(1'b0), .Q(dac1_clk_se), .R(1'b0), .S(1'b0));
  ODDR #(.DDR_CLK_EDGE("SAME_EDGE")) oddr_dac2 (.C(src_clk), .CE(1'b1), .D1(1'b1), .D2(1'b0), .Q(dac2_clk_se), .R(1'b0), .S(1'b0));
  // Optional inversion via format_shadow[0] (DAC1) and [1] (DAC2)
  wire dac1_clk_se_i = format_shadow[0] ? ~dac1_clk_se : dac1_clk_se;
  wire dac2_clk_se_i = format_shadow[1] ? ~dac2_clk_se : dac2_clk_se;
  OBUFDS ob_dac1_clk (.I(dac1_clk_se_i), .O(dac1_dataclk_p), .OB(dac1_dataclk_n));
  OBUFDS ob_dac2_clk (.I(dac2_clk_se_i), .O(dac2_dataclk_p), .OB(dac2_dataclk_n));

  // ------------------------------------------------------------
  // SELIQ differential outputs
  // ------------------------------------------------------------
  // Optional inversion via format_shadow[2] (DAC1) and [3] (DAC2)
  wire seliq1 = sel_iq ^ format_shadow[2];
  wire seliq2 = sel_iq ^ format_shadow[3];
  OBUFDS ob_dac1_seliq (.I(seliq1), .O(dac1_seliq_p), .OB(dac1_seliq_n));
  OBUFDS ob_dac2_seliq (.I(seliq2), .O(dac2_seliq_p), .OB(dac2_seliq_n));

  // External reference clock input buffer (not used by MMCM yet)
  wire clkin0_se;
  IBUFDS ibuf_clk0 (.I(clkin0_p), .IB(clkin0_n), .O(clkin0_se));

  // ------------------------------------------------------------
  // SPI master in PL and mux with PS SPI0 (owner: spi_ctrl[12], 0=PL default, 1=PS)
  // ------------------------------------------------------------
  wire [15:0] spi_clk_div = spi_ctrl[31:16];
  wire  [1:0] spi_cs_sel  = spi_ctrl[9:8];
  wire        spi_start   = spi_ctrl[0];
  wire        use_ps_spi  = spi_ctrl[12];

  wire pl_sclk, pl_mosi, pl_cs1_n, pl_cs2_n;

  spi_master_simple u_spi (
    .clk      (s_axi_aclk),
    .resetn   (s_axi_aresetn),
    .tx_data  (spi_tx),
    .clk_div  (spi_clk_div),
    .cs_sel   (spi_cs_sel),
    .start    (spi_start),
    .busy     (spi_busy),
    .rx_last  (spi_rx),
    .sclk     (pl_sclk),
    .mosi     (pl_mosi),
    .miso_a   (spi_miso_a),
    .miso_b   (spi_miso_b),
    .cs1_n    (pl_cs1_n),
    .cs2_n    (pl_cs2_n)
  );

  // Drive external pins from selected owner
  assign spi_sclk_a   = use_ps_spi ? ps_spi0_sclk_o       : pl_sclk;
  assign spi_sclk_b   = spi_sclk_a; // mirror
  assign spi_mosi_a   = use_ps_spi ? ps_spi0_mosi_o       : pl_mosi;
  assign spi_mosi_b   = spi_mosi_a; // mirror
  assign spi_dac1_cs_n= use_ps_spi ? ps_spi0_ss_o_n[0]    : pl_cs1_n;
  assign spi_dac2_cs_n= use_ps_spi ? ps_spi0_ss_o_n[1]    : pl_cs2_n;

  // Provide MISO back to PS SPI0 based on PS chip-selects
  assign ps_spi0_miso_i = (ps_spi0_ss_o_n[0] == 1'b0) ? spi_miso_a :
                          (ps_spi0_ss_o_n[1] == 1'b0) ? spi_miso_b : spi_miso_a;

  // ------------------------------------------------------------
  // Status register bits
  // ------------------------------------------------------------
  always @(posedge s_axi_aclk) begin
    if (!s_axi_aresetn) begin
      status_in <= 32'h0;
    end else begin
      status_in[0]   <= clk_locked; // clocks ok
      status_in[1]   <= 1'b1;       // fifo_ok (placeholder)
      status_in[2]   <= 1'b0;       // underrun
      status_in[3]   <= 1'b0;       // overrun
      status_in[15:8]<= 8'h00;      // error_code
    end
  end

endmodule
