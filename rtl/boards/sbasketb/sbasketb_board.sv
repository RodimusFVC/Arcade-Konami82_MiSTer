//  Based on MAME sbasketb.cpp, trackfld_a.cpp, konami1.cpp (Zsolt Vasvari, Chris Hardy, Olivier Galibert, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Super Basketball board: KONAMI-1 main CPU at 1.536 MHz (a plain 6809 when rom_dec[1] is set), Z80 sound CPU at
// 3.58 MHz driving an SN76489A (1.79 MHz), a VLM5030 (own 3.58 MHz crystal) and an 8-bit DAC.
// Video: 32 x 32 tilemap of 8 x 8 4bpp tiles; columns 6-31 scroll vertically by one register, columns 0-5 (the score
// panel) stay fixed. 64 sprites of 16 x 16 4bpp from one of two 256-byte banks (main latch Q5); sprite 63 on top,
// sprites always over the tiles. R / G / B PROMs (4 bits each), char lookup PROM (palette F0-FF) and sprite lookup PROM
// with a 4-bit sprite palette bank (3C20) on top.
// Board flip (main latch Q0) turns tiles and sprites by 180 degrees, as CRT Flip does, so the two just combine: the
// next line is drawn in unflipped coordinates (tiles into rpool 7, sprites into rpool 5 / 6) and read back mirrored.
//
// RAM pool:
//   block 0  main RAM 2000-2FFF                         A: main CPU / hiscore (while paused)
//   block 1  colour RAM 3000-33FF                       A: main CPU             B: tile fetch
//   block 2  video RAM 3400-37FF                        A: main CPU / hiscore   B: tile fetch
//   block 3  sprite RAM 3800-39FF (2 banks) + 3A00-3BFF A: main CPU             B: sprite engine
//   block 5 / 6  sprite line buffers ({opaque, lookup value}, index = x)   A: sprite engine   B: display read + clear
//   block 7  tile line buffers (two lines of 256 lookup values)           A: tile fetch      B: display read
//   block 8  Z80 RAM 4000-43FF                          A: Z80
//   block 4 unused

module sbasketb_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [3:0] rom_dec,        // [1] = plain 6809 set (KONAMI-1 decrypt off)

    input  logic  [7:0] in0,            // SYSTEM
    input  logic  [7:0] in1,            // P1
    input  logic  [7:0] in2,            // P2
    input  logic  [7:0] dsw0,           // DSW1 (coinage)
    input  logic  [7:0] dsw1,           // DSW2
    input  logic  [7:0] dsw2,           // unused

    output logic [14:0] rom0_a,     // tiles (16K)
    input  logic  [7:0] rom0_d,
    output logic [15:0] rom2_a,     // main program 6000-FFFF
    input  logic  [7:0] rom2_d,
    output logic [15:0] rom2b_a,    // Z80 sound program 0000-1FFF
    input  logic  [7:0] rom2b_d,
    output logic [15:0] rom4_a,     // sprites (48K)
    input  logic  [7:0] rom4_d,
    output logic [12:0] vlm_rom_a,  // VLM5030 speech ROM (8K)
    input  logic  [7:0] vlm_rom_d,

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

    output chip_pool_pkg::m6809_i_t    m6809_0_i,
    input  chip_pool_pkg::m6809_o_t    m6809_0_o,
    output chip_pool_pkg::z80r_i_t     z80_1_i,
    input  chip_pool_pkg::z80r_o_t     z80_1_o,
    output chip_pool_pkg::sn76489_i_t  sn76489_i,
    input  chip_pool_pkg::sn76489_o_t  sn76489_o,
    output chip_pool_pkg::vlm5030_i_t  vlm_i,
    input  chip_pool_pkg::vlm5030_o_t  vlm_o,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic  [7:0] prom_r_a,
    input  logic  [7:0] prom_r_q,
    output logic  [7:0] prom_g_a,
    input  logic  [7:0] prom_g_q,
    output logic  [7:0] prom_b_a,
    input  logic  [7:0] prom_b_q,
    output logic  [7:0] prom_clut_a,
    input  logic  [7:0] prom_clut_q,
    output logic  [7:0] prom_slut_a,
    input  logic  [7:0] prom_slut_q,

    output logic signed [15:0] audio
);

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);                  // the CPU restarts two clocks after the RAM ports come back

wire [2:0] ph = div[2:0];                           // pixel slot phase; the pixel counter moves at phase 7
assign ce_pix = (ph == 3'd7);                       // 6.144 MHz
wire   fall_q = (div == 5'd23) & ~pause_x;          // KONAMI-1 E / Q, 18.432 MHz / 12 = 1.536 MHz
wire   fall_e = (div == 5'd31) & ~pause_x;

// 14.31818 MHz / 4 for the Z80 (and the VLM5030's own 3.579545 MHz crystal), / 8 for the SN76489A
logic [25:0] acc = 26'd0;
logic        snd_tick = 1'b0, snd_half = 1'b0;
always_ff @(posedge clk) begin
    if (acc >= 26'd49152000 - 26'd3579545) begin
        acc      <= acc + 26'd3579545 - 26'd49152000;
        snd_tick <= 1'b1;
    end else begin
        acc      <= acc + 26'd3579545;
        snd_tick <= 1'b0;
    end
    if (snd_tick) snd_half <= ~snd_half;
end
wire z80_ce = snd_tick & ~pause;
wire sn_ce  = snd_tick & snd_half & ~pause;
wire vlm_ce = snd_tick & ~pause;

// 384 x 264 at 6.144 MHz: hcnt 256-511 = screen x 0-255, vcnt 256-511 = screen y 0-255 (visible 16-239)
logic [8:0] hcnt = 9'd128;
logic [8:0] vcnt = 9'd248;

always_ff @(posedge clk) begin
    if (ce_pix) begin
        if (hcnt == 9'd511) begin
            hcnt <= 9'd128;
            vcnt <= (vcnt == 9'd511) ? 9'd248 : vcnt + 9'd1;
        end else
            hcnt <= hcnt + 9'd1;
    end
end

wire [8:0] v_line = vcnt - 9'd248;
wire [8:0] hs_on  = 9'd176 + {{4{h_adj[3]}}, h_adj, 1'b0};
wire [8:0] vs_on  = v_adj[3] ? 9'd268 + {{5{1'b1}}, v_adj} : 9'd4 + {5'd0, v_adj};
wire [8:0] vs_beg = (vs_on >= 9'd264) ? vs_on - 9'd264 : vs_on;
wire [9:0] vs_dist = (v_line >= vs_beg) ? {1'b0, v_line - vs_beg} : {1'b0, v_line} + 10'd264 - {1'b0, vs_beg};

wire raw_hblank = ~hcnt[8];
wire raw_vblank = (vcnt < 9'd272) || (vcnt >= 9'd496);
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

wire line_start   = ce_pix && hcnt == 9'd128;
wire vblank_start = line_start && vcnt == 9'd496;                      // screen line 240

// Watchdog: a write to 3C00 kicks it; 128 frames without a kick resets the board CPUs
logic       wd_vb = 1'b0, wd_kick;
logic [7:0] wd_cnt = 8'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                                wd_cnt <= 8'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)   wd_cnt <= wd_cnt + 8'd1;
end
wire wd_rst  = wd_cnt[7];
wire cpu_rst = reset | wd_rst;

/////////////////////////////  KONAMI-1 main CPU  /////////////////////////////

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di, bus_d;
logic        cpu_rw, cpu_lic;
logic        irq_ff = 1'b0;

assign m6809_0_i.reset_n = ~cpu_rst;
assign m6809_0_i.halt_n  = 1'b1;
// MC6809E E / Q levels (pool m6809_0): each falls on its pulse (fall_e / fall_q); Q rises 8 clk and E 16 clk after the
// E fall (Q fall to E fall = 8 clk here); a withheld fall holds the level = the cycle stretched (pause, waits)
logic [5:0] eq_c0 = 6'd63;
logic       e_c0_r = 1'b0, q_c0_r = 1'b0;
wire        e_c0 = fall_e ? 1'b0 : (eq_c0 == 6'd15) ? 1'b1 : e_c0_r;
wire        q_c0 = fall_q ? 1'b0 : (eq_c0 == 6'd7)  ? 1'b1 : q_c0_r;
always_ff @(posedge clk) begin
    e_c0_r <= e_c0;  q_c0_r <= q_c0;
    if (fall_e)               eq_c0 <= 6'd0;
    else if (eq_c0 != 6'd63) eq_c0 <= eq_c0 + 6'd1;
end
assign m6809_0_i.cen4      = 1'b0;
assign m6809_0_i.e         = e_c0;
assign m6809_0_i.q         = q_c0;
assign m6809_0_i.mrdy      = 1'b1;
assign m6809_0_i.dmabreq_n = 1'b1;
assign m6809_0_i.tsc       = 1'b0;
assign m6809_0_i.irq_n   = ~irq_ff;
assign m6809_0_i.firq_n  = 1'b1;
assign m6809_0_i.nmi_n   = 1'b1;
assign m6809_0_i.d       = cpu_di;
assign cpu_a   = m6809_0_o.a;
assign cpu_do  = m6809_0_o.dout;
assign cpu_rw  = m6809_0_o.rw;
assign cpu_lic = m6809_0_o.lic;

// opcode fetches (the cycle after LIC, and the byte after a 10 / 11 prefix) are decrypted; vectors are not.
// The plain-6809 set (rom_dec[1]) runs the same board without the decrypt.
wire  k1_on = ~rom_dec[1];
logic lic_q = 1'b0, pfx_q = 1'b0;
wire  op_fetch = k1_on && ((lic_q && cpu_a[15:4] != 12'hFFF) || pfx_q);

function automatic [7:0] k1_key(input [15:0] a);
    case ({a[3], a[1]})
        2'b00: k1_key = 8'h22;
        2'b01: k1_key = 8'h82;
        2'b10: k1_key = 8'h28;
        2'b11: k1_key = 8'h88;
    endcase
endfunction

assign cpu_di = op_fetch ? bus_d ^ k1_key(cpu_a) : bus_d;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        lic_q <= 1'b0;
        pfx_q <= 1'b0;
    end else if (fall_e) begin
        lic_q <= cpu_lic;
        pfx_q <= op_fetch && (cpu_di == 8'h10 || cpu_di == 8'h11);
    end
end

wire cs_ram = cpu_a[15:12] == 4'h2;                 // 2000-2FFF main RAM
wire cs_col = cpu_a[15:10] == 6'b0011_00;           // 3000-33FF colour RAM
wire cs_vid = cpu_a[15:10] == 6'b0011_01;           // 3400-37FF video RAM
wire cs_spr = cpu_a[15:10] == 6'b0011_10;           // 3800-39FF sprite RAM, 3A00-3BFF RAM
wire cs_io  = cpu_a[15:10] == 6'b0011_11;           // 3C00-3FFF, decoded by A9-A7
wire cs_rom = cpu_a[15] | (cpu_a[14] & cpu_a[13]);  // 6000-FFFF
wire [2:0] io_sel = cpu_a[9:7];

assign rom2_a = cpu_a;

wire wr = fall_e & ~cpu_rw;

// hiscore: main RAM (2A26-2BB9, 20AC-20AE) and video RAM (3461-3521), through the CPU port while paused
wire hs_ram = hs_address[15:12] == 4'h2;
wire hs_vid = hs_address[15:10] == 6'b0011_01;

logic [7:0] ram_cpu_d, col_cpu_d, vid_cpu_d, spr_cpu_d;

assign pr_i[0].a_addr = {4'd0, pause ? hs_address[11:0] : cpu_a[11:0]};
assign pr_i[0].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[0].a_we   = pause ? hs_write & hs_ram : cs_ram & wr;
assign ram_cpu_d      = pr_o[0].a_q;
assign pr_i[0].b_addr = 16'd0;
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;

logic [9:0] tile_ram_a;
logic [7:0] col_d, vid_d;

assign pr_i[1].a_addr = {6'd0, cpu_a[9:0]};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_col & wr;
assign col_cpu_d      = pr_o[1].a_q;
assign pr_i[1].b_addr = {6'd0, tile_ram_a};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign col_d          = pr_o[1].b_q;

assign pr_i[2].a_addr = {6'd0, pause ? hs_address[9:0] : cpu_a[9:0]};
assign pr_i[2].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[2].a_we   = pause ? hs_write & hs_vid : cs_vid & wr;
assign vid_cpu_d      = pr_o[2].a_q;
assign pr_i[2].b_addr = {6'd0, tile_ram_a};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign vid_d          = pr_o[2].b_q;

logic [9:0] sbuf_a;
logic [7:0] sbuf_d;
assign pr_i[3].a_addr = {6'd0, cpu_a[9:0]};
assign pr_i[3].a_d    = cpu_do;
assign pr_i[3].a_we   = cs_spr & wr;
assign spr_cpu_d      = pr_o[3].a_q;
assign pr_i[3].b_addr = {6'd0, sbuf_a};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign sbuf_d         = pr_o[3].b_q;

assign hs_data_out = hs_vid ? vid_cpu_d : ram_cpu_d;

// 3E00 SYSTEM, 3E01 P1, 3E02 P2, 3E80 DSW2, 3F00 DSW1; the rest of 3C00-3FFF reads 0
logic [7:0] io_d;
always_comb begin
    case (io_sel)
        3'd4:    case (cpu_a[1:0])
                     2'd0:    io_d = in0;
                     2'd1:    io_d = in1;
                     2'd2:    io_d = in2;
                     default: io_d = 8'h00;
                 endcase
        3'd5:    io_d = dsw1;
        3'd6:    io_d = dsw0;
        default: io_d = 8'h00;
    endcase
end

always_comb begin
    if      (cs_rom) bus_d = rom2_d;
    else if (cs_ram) bus_d = ram_cpu_d;
    else if (cs_col) bus_d = col_cpu_d;
    else if (cs_vid) bus_d = vid_cpu_d;
    else if (cs_spr) bus_d = spr_cpu_d;
    else if (cs_io)  bus_d = io_d;
    else             bus_d = 8'h00;
end

// 3C00 watchdog, 3C20 sprite palette bank, 3C80-3C87 main latch (LS259: Q0 flip, Q1 IRQ enable, Q3 / Q4 coin
// counters, Q5 sprite RAM bank), 3D00 sound latch, 3D80 sound CPU IRQ, 3F80 tilemap scroll
logic [7:0] mainlatch = 8'h00;
logic [3:0] pal_bank = 4'd0;
logic [7:0] scroll = 8'h00;
logic [7:0] snd_latch = 8'h00;

wire w_io  = cs_io & wr;
wire z_trg = w_io && io_sel == 3'd3;
assign wd_kick = w_io && io_sel == 3'd0 && cpu_a[5:4] == 2'b00;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        mainlatch <= 8'h00;
        pal_bank  <= 4'd0;
        scroll    <= 8'h00;
    end else if (w_io) begin
        if (io_sel == 3'd0 && cpu_a[5:4] == 2'b10) pal_bank <= cpu_do[3:0];
        if (io_sel == 3'd1) mainlatch[cpu_a[2:0]] <= cpu_do[0];
        if (io_sel == 3'd2) snd_latch <= cpu_do;
        if (io_sel == 3'd7) scroll <= cpu_do;
    end
end

// vblank IRQ while enabled; cleared by the enable bit or when the CPU takes the IRQ vector
always_ff @(posedge clk) begin
    if (cpu_rst || !mainlatch[1])                    irq_ff <= 1'b0;
    else if (vblank_start)                           irq_ff <= 1'b1;
    else if (fall_e && cpu_rw && cpu_a == 16'hFFF8)  irq_ff <= 1'b0;
end

wire flip = mainlatch[0] ^ crt_flip;

/////////////////////////////  Z80 sound CPU, SN76489A, VLM5030, DAC  /////////////////////////////

logic [15:0] za;
logic  [7:0] z_do, z_di;
logic        z_m1_n, z_mreq_n, z_iorq_n, z_wr_n, z_rfsh_n;
logic        zirq = 1'b0;

assign z80_1_i.reset_n = ~cpu_rst;
assign z80_1_i.ce      = z80_ce;
assign z80_1_i.wait_n  = 1'b1;
assign z80_1_i.int_n   = ~zirq;
assign z80_1_i.nmi_n   = 1'b1;
assign z80_1_i.di      = z_di;
assign za       = z80_1_o.a;
assign z_do     = z80_1_o.dout;
assign z_m1_n   = z80_1_o.m1_n;
assign z_mreq_n = z80_1_o.mreq_n;
assign z_iorq_n = z80_1_o.iorq_n;
assign z_wr_n   = z80_1_o.wr_n;
assign z_rfsh_n = z80_1_o.rfsh_n;

// a main CPU write to 3D80 raises the Z80 IRQ until the CPU acknowledges it (IM 1)
always_ff @(posedge clk) begin
    if (cpu_rst)                   zirq <= 1'b0;
    else if (z_trg)                zirq <= 1'b1;
    else if (~z_m1_n & ~z_iorq_n)  zirq <= 1'b0;
end

wire       zmem = ~z_mreq_n & z_rfsh_n;
wire [2:0] zsel = za[15:13];
wire zcs_rom = zmem && zsel == 3'd0;                // 0000-1FFF
wire zcs_ram = zmem && zsel == 3'd2;                // 4000-43FF

assign rom2b_a = za;

assign pr_i[8].a_addr = {6'd0, za[9:0]};
assign pr_i[8].a_d    = z_do;
assign pr_i[8].a_we   = zcs_ram & ~z_wr_n;
assign pr_i[8].b_addr = 16'd0;
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

// 8000: 14.318 MHz / 4096 timer (Z80 clock / 1024, two bits) and VLM5030 BSY in bit 2
logic [11:0] zcyc = 12'd0;
always_ff @(posedge clk) if (z80_ce) zcyc <= zcyc + 12'd1;

always_comb begin
    if      (~z_iorq_n)             z_di = 8'hFF;
    else if (zcs_rom)               z_di = rom2b_d;
    else if (zcs_ram)               z_di = pr_o[8].a_q;
    else if (zmem && zsel == 3'd3)  z_di = snd_latch;                               // 6000
    else if (zmem && zsel == 3'd4)  z_di = {5'd0, vlm_o.bsy, zcyc[11:10]};          // 8000
    else                            z_di = 8'h00;
end

wire zwr = zmem & ~z_wr_n;
logic zwr_d = 1'b0;
always_ff @(posedge clk) zwr_d <= zwr;
wire zwr_edge = zwr & ~zwr_d;

// A000 VLM data latch (LS374), C000-DFFF VLM pins from the address (A4 = ST, A5 = RST), E000 DAC, E001 SN latch,
// E002 SN write strobe
logic [7:0] vlm_d = 8'h00;
logic       vlm_st = 1'b0, vlm_rst = 1'b0;
logic [7:0] dac = 8'h00;
logic [7:0] sn_d = 8'h00;
logic       sn_wr = 1'b0;

always_ff @(posedge clk) begin
    sn_wr <= 1'b0;
    if (cpu_rst) begin
        vlm_st  <= 1'b0;
        vlm_rst <= 1'b0;
    end else if (zwr_edge) begin
        case (zsel)
            3'd5: vlm_d <= z_do;
            3'd6: begin vlm_st <= za[4]; vlm_rst <= za[5]; end
            3'd7: case (za[1:0])
                      2'd0:    dac   <= z_do;
                      2'd1:    sn_d  <= z_do;
                      2'd2:    sn_wr <= 1'b1;
                      default: ;
                  endcase
            default: ;
        endcase
    end
end

assign sn76489_i.rst  = reset;
assign sn76489_i.ce   = sn_ce;
assign sn76489_i.wr_n = ~sn_wr;
assign sn76489_i.cs_n = ~sn_wr;
assign sn76489_i.din  = sn_d;

// The speech ROM drives the VLM data pins while ME is low, the latch otherwise; the 64K speech space holds 8K
assign vlm_rom_a   = vlm_o.a[12:0];
assign vlm_i.rst   = vlm_rst;
assign vlm_i.oscen = vlm_ce;
assign vlm_i.start = vlm_st;
assign vlm_i.vcu   = 1'b0;
assign vlm_i.d     = vlm_o.me_l ? vlm_d : (vlm_o.a[15:13] == 3'd0) ? vlm_rom_d : 8'h00;

/////////////////////////////  Tilemap: next line into the tile line buffer  /////////////////////////////

// Render and display run in unflipped coordinates (u, v); fl_r = flip used for the line being drawn, fl_d = flip of
// the line on screen
logic       fl_r = 1'b0, fl_d = 1'b0;
logic       bg_on = 1'b0;
logic       bg_buf;
logic [7:0] bg_v;
logic [7:0] bg_scr;
logic [8:0] bg_x;

wire [7:0] bg_u  = bg_x[7:0];
wire [7:0] bg_ty = bg_v + ((bg_u[7:3] >= 5'd6) ? bg_scr : 8'd0);  // columns 0-5 do not scroll

logic       a_v, b_v, c_v, d_v, e_v, f_v;
logic [7:0] a_x, b_x, c_x, d_x, e_x, f_x;
logic [2:0] a_px, b_px, a_py, b_py;
logic       c_lo, d_lo;
logic [3:0] c_col, d_col;
logic [7:0] tile_clut_a;
logic [14:0] tile_rom_a;
logic [8:0] bgw_a;
logic [7:0] bgw_d;
logic       bgw_we = 1'b0;

assign rom0_a = tile_rom_a;

// colour RAM: [7] flip y, [6] flip x, [5] code bit 8, [3:0] colour
wire [2:0] c_fx  = b_px ^ {3{col_d[6]}};
wire [2:0] c_fy  = b_py ^ {3{col_d[7]}};
wire [3:0] e_pen = d_lo ? rom0_d[3:0] : rom0_d[7:4];

always_ff @(posedge clk) begin
    if (bg_on) begin
        bg_x <= bg_x + 9'd1;
        if (bg_x == 9'd255) bg_on <= 1'b0;
    end
    if (line_start) begin
        fl_r   <= flip;
        fl_d   <= fl_r;
        bg_v   <= (vcnt[7:0] + 8'd1) ^ {8{flip}};
        bg_scr <= scroll;
        bg_buf <= ~vcnt[0];
        bg_x   <= 9'd0;
        bg_on  <= 1'b1;
    end

    // tile index -> colour / video RAM -> tile ROM -> char lookup PROM -> line buffer
    a_v  <= bg_on;
    a_x  <= bg_u;
    a_px <= bg_u[2:0];
    a_py <= bg_ty[2:0];
    tile_ram_a <= {bg_ty[7:3], bg_u[7:3]};

    b_v <= a_v; b_x <= a_x; b_px <= a_px; b_py <= a_py;

    c_v   <= b_v;
    c_x   <= b_x;
    c_lo  <= c_fx[0];
    c_col <= col_d[3:0];
    tile_rom_a <= {1'b0, col_d[5], vid_d, c_fy, c_fx[2:1]};

    d_v <= c_v; d_x <= c_x; d_lo <= c_lo; d_col <= c_col;

    e_v   <= d_v;
    e_x   <= d_x;
    tile_clut_a <= {d_col, e_pen};

    f_v <= e_v; f_x <= e_x;

    bgw_we <= f_v;
    bgw_a  <= {bg_buf, f_x};
    bgw_d  <= {4'd0, prom_clut_q[3:0]};
end

assign prom_clut_a = tile_clut_a;

wire [7:0] rd_x = hcnt[7:0] ^ {8{fl_d}};
logic [7:0] bg_q;
assign pr_i[7].a_addr = {7'd0, bgw_a};
assign pr_i[7].a_d    = bgw_d;
assign pr_i[7].a_we   = bgw_we;
assign pr_i[7].b_addr = {7'd0, vcnt[0], rd_x};
assign pr_i[7].b_d    = 8'd0;
assign pr_i[7].b_we   = 1'b0;
assign bg_q           = pr_o[7].b_q;

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite RAM bank (256 bytes at 3800 or 3900): 64 x {code, attr, x, y}; attr [7] flip y, [6] flip x, [5] code bit 8,
// [3:0] colour. x = y = 0 hides the sprite. Raw pen 0 is transparent; later sprites cover earlier ones.
logic       sp_buf;
logic [7:0] lb_wr_a, lb_wr_d;
logic       lb_wr = 1'b0;
logic [7:0] lb_q0, lb_q1;
wire        rd_sel  = vcnt[0];
wire        clr_now = ph == 3'd2 && !raw_hblank;   // after the display read at phase 1

wire wr0 = lb_wr & ~sp_buf, wr1 = lb_wr & sp_buf;

assign pr_i[5].a_addr = {8'd0, lb_wr_a};
assign pr_i[5].a_d    = lb_wr_d;
assign pr_i[5].a_we   = wr0;
assign pr_i[5].b_addr = {8'd0, rd_x};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = clr_now & ~rd_sel;
assign lb_q0          = pr_o[5].b_q;

assign pr_i[6].a_addr = {8'd0, lb_wr_a};
assign pr_i[6].a_d    = lb_wr_d;
assign pr_i[6].a_we   = wr1;
assign pr_i[6].b_addr = {8'd0, rd_x};
assign pr_i[6].b_d    = 8'd0;
assign pr_i[6].b_we   = clr_now & rd_sel;
assign lb_q1          = pr_o[6].b_q;

wire [7:0] lb_q = rd_sel ? lb_q1 : lb_q0;

typedef enum logic [2:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_Y3, SP_A0, SP_A1, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [5:0] sp_slot;
logic [7:0] sp_line;
logic       sp_bank;
logic [7:0] sp_y, sp_x, sp_attr;
logic [8:0] sp_code;
logic [3:0] sp_row;
logic [3:0] sp_k;

wire [8:0] sp_dy  = {1'b0, sp_line} - {1'b0, sp_y};
wire [3:0] sp_col = sp_attr[6] ? ~sp_k : sp_k;
wire [8:0] sp_cd  = {sp_attr[5], sbuf_d};
// 384 codes in 48K: codes 384-511 wrap to 0-127
wire [8:0] sp_ce  = (sp_cd[8] & sp_cd[7]) ? {2'b00, sp_cd[6:0]} : sp_cd;

logic       p_v[2], q_v[2], q_op;
logic       p_lo[2];
logic [3:0] p_col[2];
logic [8:0] p_x[2], q_x[2];
logic [15:0] spr_rom_a;
logic [7:0] spr_slut_a;

assign rom4_a      = spr_rom_a;
assign prom_slut_a = spr_slut_a;

wire [3:0] p_pen = p_lo[1] ? rom4_d[3:0] : rom4_d[7:4];

always_ff @(posedge clk) begin
    // sprite ROM byte = {code, row, column pair}: 8 bytes per row, high nibble = left pixel
    p_v[0]    <= sp_st == SP_PIX;
    p_lo[0]   <= sp_col[0];
    p_col[0]  <= sp_attr[3:0];
    p_x[0]    <= {1'b0, sp_x} + {5'd0, sp_k};
    spr_rom_a <= {sp_code, sp_row, sp_col[3:1]};
    p_v[1] <= p_v[0]; p_lo[1] <= p_lo[0]; p_col[1] <= p_col[0]; p_x[1] <= p_x[0];
    spr_slut_a <= {p_col[1], p_pen};
    q_v[0] <= p_v[1];
    q_x[0] <= p_x[1];
    q_op   <= p_pen != 4'd0;
    q_v[1] <= q_v[0] & q_op;
    q_x[1] <= q_x[0];
    lb_wr   <= q_v[1] && !q_x[1][8];
    lb_wr_a <= q_x[1][7:0];
    lb_wr_d <= {3'b000, 1'b1, prom_slut_q[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin sbuf_a <= {1'b0, sp_bank, sp_slot, 2'd3}; sp_st <= SP_Y1; end
        SP_Y1: begin sbuf_a <= {1'b0, sp_bank, sp_slot, 2'd2}; sp_st <= SP_Y2; end
        SP_Y2: begin sp_y <= sbuf_d; sbuf_a <= {1'b0, sp_bank, sp_slot, 2'd1}; sp_st <= SP_Y3; end
        SP_Y3: begin
            sp_x <= sbuf_d;
            if ((sbuf_d != 8'd0 || sp_y != 8'd0) && sp_dy[8:4] == 5'd0) begin
                sp_row <= sp_dy[3:0];
                sbuf_a <= {1'b0, sp_bank, sp_slot, 2'd0};
                sp_st  <= SP_A0;
            end else if (sp_slot == 6'd63)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot + 6'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin sp_attr <= sbuf_d; sp_st <= SP_A1; end
        SP_A1: begin
            sp_code <= sp_ce;
            if (sp_attr[7]) sp_row <= ~sp_row;
            sp_k  <= 4'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 4'd1;
            if (sp_k == 4'd15) begin
                if (sp_slot == 6'd63)
                    sp_st <= SP_IDLE;
                else begin
                    sp_slot <= sp_slot + 6'd1;
                    sp_st   <= SP_Y0;
                end
            end
        end
        default: sp_st <= SP_IDLE;
    endcase

    if (line_start) begin
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{flip}};
        sp_buf  <= ~vcnt[0];
        sp_bank <= mainlatch[5];
        sp_slot <= 6'd0;
        sp_st   <= SP_Y0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Palette index = {sprite palette bank, sprite lookup} for an opaque sprite pixel, else {F, char lookup}
logic [7:0] pal_a;

always_ff @(posedge clk)
    if (ph == 3'd1) pal_a <= lb_q[4] ? {pal_bank, lb_q[3:0]} : {4'hF, bg_q[3:0]};

assign prom_r_a = pal_a;
assign prom_g_a = pal_a;
assign prom_b_a = pal_a;

// 4-bit guns: 2k / 1k / 470 / 220 ohm with a 1k pull-down
function automatic [7:0] dac4(input [3:0] b);
    case (b)
        4'd0:  dac4 = 8'd0;   4'd1:  dac4 = 8'd16;  4'd2:  dac4 = 8'd31;  4'd3:  dac4 = 8'd47;
        4'd4:  dac4 = 8'd66;  4'd5:  dac4 = 8'd82;  4'd6:  dac4 = 8'd98;  4'd7:  dac4 = 8'd113;
        4'd8:  dac4 = 8'd142; 4'd9:  dac4 = 8'd157; 4'd10: dac4 = 8'd173; 4'd11: dac4 = 8'd189;
        4'd12: dac4 = 8'd208; 4'd13: dac4 = 8'd224; 4'd14: dac4 = 8'd239; default: dac4 = 8'd255;
    endcase
endfunction

always_ff @(posedge clk) begin
    if (ce_pix) begin
        video_hblank <= raw_hblank;
        video_vblank <= raw_vblank;
        video_hs     <= raw_hs;
        video_vs     <= raw_vs;
        if (raw_hblank | raw_vblank) begin
            video_r <= 8'd0;
            video_g <= 8'd0;
            video_b <= 8'd0;
        end else begin
            video_r <= dac4(prom_r_q[3:0]);
            video_g <= dac4(prom_g_q[3:0]);
            video_b <= dac4(prom_b_q[3:0]);
        end
    end
end

/////////////////////////////  Audio  /////////////////////////////

// SN76489A (gain 1.0), VLM5030 (1.0) and the 8-bit DAC (0.4 of its full swing) summed, then a slow DC tracker.
// Scale: one full-scale unit = 32768 (SN +-1020 x 16 = 4 channels at full volume, VLM +-512 x 64, DAC 103 per step).
logic [7:0] fdiv = 8'd0;
always_ff @(posedge clk) fdiv <= fdiv + 8'd1;

wire signed [10:0] sn_snd  = sn76489_o.sound;
wire signed  [9:0] vlm_snd = vlm_o.audio;
wire signed [31:0] dac_x   = 32'({dac, 6'd0}) + 32'({dac, 5'd0}) + 32'({dac, 2'd0}) + 32'({dac, 1'b0}) + 32'(dac);
wire signed [31:0] mix     = (32'(sn_snd) <<< 4) + (32'(vlm_snd) <<< 6) + dac_x;
wire signed [47:0] mix_f   = 48'(mix) <<< 16;          // tracker keeps 16 fractional bits, so it settles to zero
logic signed [47:0] dc = 48'sd0;
always_ff @(posedge clk) if (fdiv == 8'd0) dc <= dc + ((mix_f - dc) >>> 12);

wire signed [31:0] ac = mix - 32'(dc >>> 16);
assign audio = ac > 32'sd32767 ? 16'sd32767 : ac < -32'sd32768 ? -16'sd32768 : ac[15:0];

assign pr_i[4] = '0;

endmodule
