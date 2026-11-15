//============================================================================
//  board_template.sv - Konami82 board template (NOT in files.qip, never compiled).
//  Copyright (C) 2026 Rodimus
//
//  Boards never instantiate a CPU, sound chip, ROM store or board RAM. Drive the pool ports. Copy this file to start a board.
//  Pools: rtl/konami82_dispatcher.sv (chip_pool_pkg slots, Shared ROM blocks, Shared RAM pool rpool 0-8).
//  Boards go in rtl/boards/<board>/; replace the board's tie-off in the dispatcher.
//============================================================================

module board_template
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,          // core reset | this board inactive
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [7:0] in0,
    input  logic  [7:0] in1,
    input  logic  [7:0] in2,
    input  logic  [7:0] dsw0,
    input  logic  [7:0] dsw1,

    output logic [14:0] rom0_a,
    input  logic  [7:0] rom0_d,
    output logic [13:0] rom1_a,
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,
    input  logic  [7:0] rom2_d,

    input  logic        crt_flip,
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,

    output logic  [7:0] snd_latch,
    output logic        snd_irq,

    output chip_pool_pkg::z80r_i_t           z80_0_i,
    input  chip_pool_pkg::z80r_o_t           z80_0_o,
    output chip_pool_pkg::z80r_i_t           z80_1_i,
    input  chip_pool_pkg::z80r_o_t           z80_1_o,
    output chip_pool_pkg::m6809r_i_t         m6809_0_i,
    input  chip_pool_pkg::m6809r_o_t         m6809_0_o,
    output chip_pool_pkg::m6809r_i_t         m6809_1_i,
    input  chip_pool_pkg::m6809r_o_t         m6809_1_o,
    output chip_pool_pkg::ay_i_t       [4:0] ay_i,
    input  chip_pool_pkg::ay_o_t       [4:0] ay_o,
    output chip_pool_pkg::mcs48_i_t          mcs48_0_i,
    input  chip_pool_pkg::mcs48_o_t          mcs48_0_o,
    output chip_pool_pkg::sn76489_i_t  [2:0] sn76489_i,
    input  chip_pool_pkg::sn76489_o_t  [2:0] sn76489_o,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,

    output logic  [4:0] prom_pal_a,
    input  logic  [7:0] prom_pal_q,

    output logic signed [15:0] audio
);

assign ce_pix       = 1'b0;
assign rom0_a       = 15'd0;
assign rom1_a       = 14'd0;
assign rom2_a       = 16'd0;
assign video_r      = 8'd0;
assign video_g      = 8'd0;
assign video_b      = 8'd0;
assign video_hs     = 1'b0;
assign video_vs     = 1'b0;
assign video_hblank = 1'b1;
assign video_vblank = 1'b1;
assign snd_latch    = 8'd0;
assign snd_irq      = 1'b0;
assign z80_0_i      = '0;
assign z80_1_i      = '0;
assign m6809_0_i    = '0;
assign m6809_1_i    = '0;
assign ay_i         = '0;
assign mcs48_0_i    = '0;
assign sn76489_i    = '0;
assign hs_data_out  = 8'd0;
assign pr_i         = '0;
assign prom_pal_a   = 5'd0;
assign audio        = 16'sd0;

endmodule
