//  Based on MAME mikie.cpp (Allard van der Bas, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Mikie board: 6809 main, Z80 sound, 2x SN76489A. 32x32 tilemap of 8x8 4bpp tiles, 36 sprites of 16x16 4bpp in two
// byte-interleaved banks, R / G / B / char lookup / sprite lookup PROMs and a 3-bit palette bank.
// The next line's tiles are drawn into a line buffer (rpool 7) and its sprites into the sprite line buffers
// (rpool 5 / 6) during the current line; the mixer reads both. Category 1 tiles cover the sprites.
// Board flip (latch Q6): the tilemap turns on both axes, the sprites mirror vertically only (the game writes
// mirrored sprite X itself). CRT Flip turns the whole picture.
//
// RAM pool: 0 = 3000-37FF (000-7FF) + 0000-00FF (800-8FF); 1 = 3C00-3FFF video RAM; 2 = 3800-3BFF colour RAM;
// 3 = 2800-2FFF sprite / work RAM (hiscore through port A while paused); 5 / 6 = sprite line buffers;
// 7 = tile line buffers; 8 = Z80 RAM 4000-43FF; 4 unused.

module mikie_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [7:0] in0,            // SYSTEM
    input  logic  [7:0] in1,            // P1
    input  logic  [7:0] in2,            // P2
    input  logic  [7:0] dsw0,           // DSW1 (coinage)
    input  logic  [7:0] dsw1,           // DSW2
    input  logic  [7:0] dsw2,           // DSW3

    output logic [13:0] rom1_a,     // tiles
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,     // 6809 program 6000-FFFF
    input  logic  [7:0] rom2_d,
    output logic [15:0] rom2b_a,    // Z80 sound program 0000-1FFF
    input  logic  [7:0] rom2b_d,
    output logic [15:0] rom4_a,     // sprites
    input  logic  [7:0] rom4_d,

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
    output chip_pool_pkg::sn76489_i_t  [1:0] sn76489_i,
    input  chip_pool_pkg::sn76489_o_t  [1:0] sn76489_o,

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
wire pause_x = pause | (|pause_d);                  // the CPUs restart two clocks after the RAM ports come back

assign ce_pix = (div[2:0] == 3'd7);                 // 6.144 MHz
wire   fall_q = (div == 5'd23) & ~pause_x;          // 6809 E = 1.536 MHz
wire   fall_e = (div == 5'd31) & ~pause_x;

// 14.31818 MHz / 4 for the Z80 and SN76489A #2, / 8 for SN76489A #1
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
wire sn1_ce = snd_tick & snd_half & ~pause;
wire sn2_ce = snd_tick & ~pause;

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

// hcnt 256-511 = screen x 0-255, vcnt 256-511 = screen y 0-255 (visible 16-239)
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

// Watchdog: a write to 2100 kicks it; 128 frames without a kick resets the board
logic       wd_vb = 1'b0, wd_kick;
logic [7:0] wd_cnt = 8'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                                wd_cnt <= 8'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)   wd_cnt <= wd_cnt + 8'd1;
end
wire wd_rst  = wd_cnt[7];
wire cpu_rst = reset | wd_rst;

/////////////////////////////  6809  /////////////////////////////

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di;
logic        cpu_rw;
logic        irq_ff = 1'b0;

assign m6809_0_i.reset_n = ~wd_rst;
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
assign cpu_a  = m6809_0_o.a;
assign cpu_do = m6809_0_o.dout;
assign cpu_rw = m6809_0_o.rw;

wire cs_lo  = cpu_a[15:8]  == 8'h00;                // 0000-00FF RAM
wire cs_lat = cpu_a[15:3]  == 13'h0400;             // 2000-2007 main latch
wire cs_wd  = cpu_a[15:8]  == 8'h21;                // 2100 watchdog
wire cs_pb  = cpu_a[15:8]  == 8'h22;                // 2200 palette bank
wire cs_i24 = cpu_a[15:8]  == 8'h24;                // 2400-2403 inputs / 2400 sound latch
wire cs_i25 = cpu_a[15:8]  == 8'h25;                // 2500-2501 DIP switches
wire cs_spr = cpu_a[15:11] == 5'b0010_1;            // 2800-2FFF sprite / work RAM
wire cs_ram = cpu_a[15:11] == 5'b0011_0;            // 3000-37FF work RAM
wire cs_col = cpu_a[15:10] == 6'b0011_10;           // 3800-3BFF colour RAM
wire cs_vid = cpu_a[15:10] == 6'b0011_11;           // 3C00-3FFF video RAM
wire cs_rom = cpu_a[15:14] != 2'b00;                // 4000-FFFF (4000-5FFF unpopulated)

assign rom2_a = cpu_a;

wire wr = fall_e & ~cpu_rw;

logic [9:0] tile_ram_a;
logic [7:0] vid_cpu_d, col_cpu_d, vid_d, col_d;

assign pr_i[1].a_addr = {6'd0, cpu_a[9:0]};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_vid & wr;
assign vid_cpu_d      = pr_o[1].a_q;
assign pr_i[1].b_addr = {6'd0, tile_ram_a};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d          = pr_o[1].b_q;

assign pr_i[2].a_addr = {6'd0, cpu_a[9:0]};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr;
assign col_cpu_d      = pr_o[2].a_q;
assign pr_i[2].b_addr = {6'd0, tile_ram_a};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d          = pr_o[2].b_q;

// 2800-2FFF: the sprite engine reads 2800-288F on port B; port A is the CPU's, or the hiscore's while paused
logic [7:0] sbuf_a;
logic [7:0] spr_cpu_d, sbuf_d;
wire        hs_cs = hs_address[15:11] == 5'b0010_1;
assign pr_i[3].a_addr = pause ? {5'd0, hs_address[10:0]} : {5'd0, cpu_a[10:0]};
assign pr_i[3].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[3].a_we   = pause ? hs_cs & hs_write : cs_spr & wr;
assign spr_cpu_d      = pr_o[3].a_q;
assign pr_i[3].b_addr = {8'd0, sbuf_a};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign sbuf_d         = pr_o[3].b_q;
assign hs_data_out    = spr_cpu_d;

logic [7:0] ram_cpu_d;
wire [11:0] ram_aa = cs_lo ? {4'b1000, cpu_a[7:0]} : {1'b0, cpu_a[10:0]};
assign pr_i[0].a_addr = {4'd0, ram_aa};
assign pr_i[0].a_d    = cpu_do;
assign pr_i[0].a_we   = (cs_lo | cs_ram) & wr;
assign ram_cpu_d      = pr_o[0].a_q;
assign pr_i[0].b_addr = 16'd0;
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;

assign pr_i[4] = '0;

logic [7:0] io_d;
always_comb begin
    io_d = 8'h00;
    if (cs_i24)
        case (cpu_a[7:0])
            8'h00:   io_d = in0;
            8'h01:   io_d = in1;
            8'h02:   io_d = in2;
            8'h03:   io_d = dsw2;
            default: io_d = 8'h00;
        endcase
    else if (cs_i25)
        case (cpu_a[7:0])
            8'h00:   io_d = dsw0;
            8'h01:   io_d = dsw1;
            default: io_d = 8'h00;
        endcase
end

always_comb begin
    if      (cs_rom)          cpu_di = rom2_d;
    else if (cs_lo | cs_ram)  cpu_di = ram_cpu_d;
    else if (cs_spr)          cpu_di = spr_cpu_d;
    else if (cs_col)          cpu_di = col_cpu_d;
    else if (cs_vid)          cpu_di = vid_cpu_d;
    else                      cpu_di = io_d;
end

// Main latch (LS259): Q2 sound IRQ trigger, Q6 flip screen, Q7 IRQ enable (clearing it drops the request)
logic [7:0] mainlatch = 8'h00;
logic [2:0] pal_bank = 3'd0;
logic [7:0] sound_latch = 8'h00;

assign wd_kick = cs_wd & wr;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        mainlatch <= 8'h00;
        pal_bank  <= 3'd0;
    end else if (wr) begin
        if (cs_lat) mainlatch[cpu_a[2:0]] <= cpu_do[0];
        if (cs_pb)  pal_bank <= cpu_do[2:0];
        if (cs_i24 && cpu_a[7:0] == 8'h00) sound_latch <= cpu_do;
    end
end

always_ff @(posedge clk) begin
    if (cpu_rst || !mainlatch[7]) irq_ff <= 1'b0;
    else if (vblank_start)        irq_ff <= 1'b1;
end

wire gflip = mainlatch[6];
wire tflip = gflip ^ crt_flip;

/////////////////////////////  Z80 sound  /////////////////////////////

logic [15:0] za;
logic  [7:0] z_do, z_di;
logic        z_m1_n, z_mreq_n, z_iorq_n, z_wr_n, z_rfsh_n;
logic        zirq_ff = 1'b0, trig_d = 1'b0;

assign z80_1_i.reset_n = ~cpu_rst;
assign z80_1_i.ce      = z80_ce;
assign z80_1_i.wait_n  = 1'b1;
assign z80_1_i.int_n   = ~zirq_ff;
assign z80_1_i.nmi_n   = 1'b1;
assign z80_1_i.di      = z_di;
assign za       = z80_1_o.a;
assign z_do     = z80_1_o.dout;
assign z_m1_n   = z80_1_o.m1_n;
assign z_mreq_n = z80_1_o.mreq_n;
assign z_iorq_n = z80_1_o.iorq_n;
assign z_wr_n   = z80_1_o.wr_n;
assign z_rfsh_n = z80_1_o.rfsh_n;

// Latch Q2 rising edge raises the Z80 IRQ until the CPU acknowledges it
always_ff @(posedge clk) begin
    trig_d <= mainlatch[2];
    if (cpu_rst)                         zirq_ff <= 1'b0;
    else if (mainlatch[2] & ~trig_d)     zirq_ff <= 1'b1;
    else if (~z_m1_n & ~z_iorq_n)        zirq_ff <= 1'b0;
end

wire zmem    = ~z_mreq_n & z_rfsh_n;
wire zcs_rom = zmem && za[15:14] == 2'b00;          // 0000-3FFF (2000-3FFF unpopulated)
wire zcs_ram = zmem && za[15:10] == 6'b0100_00;     // 4000-43FF
wire zcs_io  = zmem && za[15:8]  == 8'h80;          // 8002 SN #1, 8003 latch, 8004 SN #2, 8005 timer

assign rom2b_a = za;

assign pr_i[8].a_addr = {6'd0, za[9:0]};
assign pr_i[8].a_d    = z_do;
assign pr_i[8].a_we   = zcs_ram & ~z_wr_n;
assign pr_i[8].b_addr = 16'd0;
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

// 8005: Z80 cycle count / 512
logic [16:0] zcyc = 17'd0;
always_ff @(posedge clk) if (z80_ce) zcyc <= zcyc + 17'd1;

always_comb begin
    if      (~z_iorq_n)                    z_di = 8'hFF;
    else if (zcs_rom)                      z_di = rom2b_d;
    else if (zcs_ram)                      z_di = pr_o[8].a_q;
    else if (zcs_io && za[7:0] == 8'h03)   z_di = sound_latch;
    else if (zcs_io && za[7:0] == 8'h05)   z_di = zcyc[16:9];
    else                                   z_di = 8'h00;
end

wire zwr = zmem & ~z_wr_n;
logic zwr_d = 1'b0;
always_ff @(posedge clk) zwr_d <= zwr;
wire zwr_edge = zwr & ~zwr_d;

logic [7:0] sn_d = 8'h00;
logic [1:0] sn_wr = 2'b00;
always_ff @(posedge clk) begin
    sn_wr <= 2'b00;
    if (zwr_edge && zcs_io && za[7:0] == 8'h02) begin sn_d <= z_do; sn_wr[0] <= 1'b1; end
    if (zwr_edge && zcs_io && za[7:0] == 8'h04) begin sn_d <= z_do; sn_wr[1] <= 1'b1; end
end

assign sn76489_i[0].rst  = reset;
assign sn76489_i[0].ce   = sn1_ce;
assign sn76489_i[0].wr_n = ~sn_wr[0];
assign sn76489_i[0].cs_n = ~sn_wr[0];
assign sn76489_i[0].din  = sn_d;
assign sn76489_i[1].rst  = reset;
assign sn76489_i[1].ce   = sn2_ce;
assign sn76489_i[1].wr_n = ~sn_wr[1];
assign sn76489_i[1].cs_n = ~sn_wr[1];
assign sn76489_i[1].din  = sn_d;

/////////////////////////////  Tilemap: next line into the tile line buffer  /////////////////////////////

// Line buffer entry = {category, char lookup value}; two halves (bit 8 = line parity)
logic       bg_on = 1'b0;
logic       bg_buf;
logic [7:0] bg_ty;
logic [8:0] bg_x;

wire [7:0] bg_lx = bg_x[7:0] ^ {8{tflip}};

logic       a_v, b_v, c_v, d_v, e_v, f_v;
logic [7:0] a_x, b_x, c_x, d_x, e_x, f_x;
logic [2:0] a_px, b_px;
logic       c_lo, d_lo;
logic [3:0] c_col, d_col;
logic       c_cat, d_cat, e_cat, f_cat;
logic [7:0] tile_clut_a;
logic [13:0] tile_rom_a;
logic [8:0] bgw_a;
logic [7:0] bgw_d;
logic       bgw_we = 1'b0;

assign rom1_a = tile_rom_a;

wire [2:0] c_fx  = b_px ^ {3{col_d[6]}};
wire [2:0] c_fy  = bg_ty[2:0] ^ {3{col_d[7]}};
wire [3:0] e_pen = d_lo ? rom1_d[3:0] : rom1_d[7:4];

always_ff @(posedge clk) begin
    if (bg_on) begin
        bg_x <= bg_x + 9'd1;
        if (bg_x == 9'd255) bg_on <= 1'b0;
    end
    if (line_start) begin
        bg_ty  <= (vcnt[7:0] + 8'd1) ^ {8{tflip}};
        bg_buf <= ~vcnt[0];
        bg_x   <= 9'd0;
        bg_on  <= 1'b1;
    end

    // tile index -> video / colour RAM -> tile ROM -> char lookup PROM -> line buffer
    a_v  <= bg_on;
    a_x  <= bg_x[7:0];
    a_px <= bg_lx[2:0];
    tile_ram_a <= {bg_ty[7:3], bg_lx[7:3]};

    b_v <= a_v; b_x <= a_x; b_px <= a_px;

    c_v   <= b_v;
    c_x   <= b_x;
    c_lo  <= c_fx[0];
    c_col <= col_d[3:0];
    c_cat <= col_d[4];
    tile_rom_a <= {col_d[5], vid_d, c_fy, c_fx[2:1]};

    d_v <= c_v; d_x <= c_x; d_lo <= c_lo; d_col <= c_col; d_cat <= c_cat;

    e_v   <= d_v;
    e_x   <= d_x;
    e_cat <= d_cat;
    tile_clut_a <= {d_col, e_pen};

    f_v <= e_v; f_x <= e_x; f_cat <= e_cat;

    bgw_we <= f_v;
    bgw_a  <= {bg_buf, f_x};
    bgw_d  <= {3'b000, f_cat, prom_clut_q[3:0]};
end

assign prom_clut_a = tile_clut_a;

logic [8:0] bg_rd_a;
logic [7:0] bg_q;
assign pr_i[7].a_addr = {7'd0, bgw_a};
assign pr_i[7].a_d    = bgw_d;
assign pr_i[7].a_we   = bgw_we;
assign pr_i[7].b_addr = {7'd0, bg_rd_a};
assign pr_i[7].b_d    = 8'd0;
assign pr_i[7].b_we   = 1'b0;
assign bg_q           = pr_o[7].b_q;

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite RAM 2800-288F: 36 x {attr, y, code, x}; attr [6] code bit 7, [5] flip y, [4] no flip x, [3:0] colour;
// code byte [7] code bit 6, [6] bank, [5:0] code bits 5-0. Raw pixel 0 is transparent; later sprites cover earlier.
logic       rd_sel;
logic       sp_buf;
logic [7:0] lb_rd_a;
logic [7:0] lb_q0, lb_q1;
logic [7:0] lb_wr_a, lb_wr_d;
logic       lb_wr = 1'b0;
logic [7:0] clr_a;
logic       clr_wr = 1'b0;

wire clr0 = clr_wr & ~rd_sel, clr1 = clr_wr & rd_sel;
wire wr0  = lb_wr  & ~sp_buf, wr1  = lb_wr  & sp_buf;

assign pr_i[5].a_addr = {8'd0, clr0 ? clr_a : lb_wr_a};
assign pr_i[5].a_d    = clr0 ? 8'h00 : lb_wr_d;
assign pr_i[5].a_we   = clr0 | wr0;
assign pr_i[5].b_addr = {8'd0, lb_rd_a};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = 1'b0;
assign lb_q0          = pr_o[5].b_q;

assign pr_i[6].a_addr = {8'd0, clr1 ? clr_a : lb_wr_a};
assign pr_i[6].a_d    = clr1 ? 8'h00 : lb_wr_d;
assign pr_i[6].a_we   = clr1 | wr1;
assign pr_i[6].b_addr = {8'd0, lb_rd_a};
assign pr_i[6].b_d    = 8'd0;
assign pr_i[6].b_we   = 1'b0;
assign lb_q1          = pr_o[6].b_q;

wire [7:0] lb_q = rd_sel ? lb_q1 : lb_q0;

typedef enum logic [3:0] { SP_IDLE, SP_R0, SP_R1, SP_R2, SP_R3, SP_R4, SP_R5, SP_CHK, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [5:0] sp_slot;
logic [7:0] sp_line;
logic [7:0] sp_attr, sp_y, sp_cb, sp_x;
logic [3:0] sp_row;
logic [3:0] sp_k;
logic       sp_ph;

wire [7:0] sp_dy  = gflip ? sp_line - sp_y + 8'd2 : sp_line + sp_y + 8'd12;
wire [3:0] sp_col = sp_attr[4] ? sp_k : ~sp_k;                         // attr bit 4 set = not mirrored
wire [7:0] sp_code = {sp_attr[6], sp_cb[7], sp_cb[5:0]};

logic       s_v[2], s_ph[2];
logic [1:0] s_c[2];
logic [3:0] s_col[2];
logic [8:0] s_x[2];
logic [7:0] lo_byte;
logic       t_v[2], t_op[2];
logic [8:0] t_x[2];
logic [15:0] spr_rom_a;
logic [7:0] spr_slut_a;

assign rom4_a      = spr_rom_a;
assign prom_slut_a = spr_slut_a;

wire [1:0] pc    = s_c[1];
wire [3:0] p_pen = {lo_byte[3'd7 - {1'b0, pc}], lo_byte[3'd3 - {1'b0, pc}], rom4_d[3'd7 - {1'b0, pc}], rom4_d[3'd3 - {1'b0, pc}]};

always_ff @(posedge clk) begin
    // byte = {plane 2/3 half, code, row[3], group (32 / 16 / 0 / 48 for columns 0-3 / 4-7 / 8-11 / 12-15), row[2:0], bank}
    s_v[0]   <= sp_st == SP_PIX;
    s_ph[0]  <= sp_ph;
    s_c[0]   <= sp_col[1:0];
    s_col[0] <= sp_attr[3:0];
    s_x[0]   <= {1'b0, sp_x} + {5'd0, sp_k};
    spr_rom_a <= {sp_ph, sp_code, sp_row[3], ~(sp_col[3] ^ sp_col[2]), sp_col[2], sp_row[2:0], sp_cb[6]};
    s_v[1] <= s_v[0]; s_ph[1] <= s_ph[0]; s_c[1] <= s_c[0]; s_col[1] <= s_col[0]; s_x[1] <= s_x[0];

    if (s_v[1] && !s_ph[1]) lo_byte <= rom4_d;
    t_v[0] <= s_v[1] && s_ph[1];
    t_x[0] <= s_x[1];
    t_op[0] <= p_pen != 4'd0;
    if (s_v[1] && s_ph[1]) spr_slut_a <= {s_col[1], p_pen};
    t_v[1] <= t_v[0]; t_x[1] <= t_x[0]; t_op[1] <= t_op[0];

    lb_wr   <= t_v[1] && !t_x[1][8] && t_op[1];
    lb_wr_a <= t_x[1][7:0] ^ {8{crt_flip}};
    lb_wr_d <= {3'b000, 1'b1, prom_slut_q[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_R0: begin sbuf_a <= {sp_slot, 2'd0}; sp_st <= SP_R1; end
        SP_R1: begin sbuf_a <= {sp_slot, 2'd1}; sp_st <= SP_R2; end
        SP_R2: begin sbuf_a <= {sp_slot, 2'd2}; sp_attr <= sbuf_d; sp_st <= SP_R3; end
        SP_R3: begin sbuf_a <= {sp_slot, 2'd3}; sp_y    <= sbuf_d; sp_st <= SP_R4; end
        SP_R4: begin                            sp_cb   <= sbuf_d; sp_st <= SP_R5; end
        SP_R5: begin                            sp_x    <= sbuf_d; sp_st <= SP_CHK; end
        SP_CHK: begin
            if (sp_dy[7:4] == 4'd0) begin
                sp_row <= (sp_attr[5] ^ gflip) ? ~sp_dy[3:0] : sp_dy[3:0];
                sp_k   <= 4'd0;
                sp_ph  <= 1'b0;
                sp_st  <= SP_PIX;
            end else if (sp_slot == 6'd35)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot + 6'd1;
                sp_st   <= SP_R0;
            end
        end
        SP_PIX: begin
            sp_ph <= ~sp_ph;
            if (sp_ph) begin
                sp_k <= sp_k + 4'd1;
                if (sp_k == 4'd15) begin
                    if (sp_slot == 6'd35)
                        sp_st <= SP_IDLE;
                    else begin
                        sp_slot <= sp_slot + 6'd1;
                        sp_st   <= SP_R0;
                    end
                end
            end
        end
        default: sp_st <= SP_IDLE;
    endcase

    if (line_start) begin
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{crt_flip}};
        sp_buf  <= ~vcnt[0];
        sp_slot <= 6'd0;
        sp_st   <= SP_R0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Palette index = {bank, 1, char lookup} for tiles, {bank, 0, sprite lookup} for sprites
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic [7:0] pal_a;

wire       bg_cat = bg_q[4];
wire [3:0] bg_lut = bg_q[3:0];
wire       sp_op  = lb_q[4];
wire [3:0] sp_lut = lb_q[3:0];

always_ff @(posedge clk) begin
    clr_wr <= 1'b0;

    if (ce_pix) begin
        bg_rd_a <= {vcnt[0], hcnt[7:0]};
        lb_rd_a <= hcnt[7:0];
        clr_a   <= hcnt[7:0];
        rd_sel  <= vcnt[0];
        hb_d    <= raw_hblank;
        vb_d    <= raw_vblank;
        hs_d    <= raw_hs;
        vs_d    <= raw_vs;
        mix_st  <= 3'd1;
    end else begin
        case (mix_st)
            3'd1: mix_st <= 3'd2;
            3'd2: begin
                if (!hb_d) clr_wr <= 1'b1;
                if (bg_cat || !sp_op) pal_a <= {pal_bank, 1'b1, bg_lut};
                else                  pal_a <= {pal_bank, 1'b0, sp_lut};
                mix_st <= 3'd3;
            end
            3'd3: mix_st <= 3'd0;
            default: mix_st <= 3'd0;
        endcase
    end
end

assign prom_r_a = pal_a;
assign prom_g_a = pal_a;
assign prom_b_a = pal_a;

// 4-bit guns: 2.2k / 1k / 470 / 220 ohm into 470 ohm
function automatic [7:0] dac4(input [3:0] b);
    case (b)
        4'd0:  dac4 = 8'd0;   4'd1:  dac4 = 8'd14;  4'd2:  dac4 = 8'd31;  4'd3:  dac4 = 8'd46;
        4'd4:  dac4 = 8'd67;  4'd5:  dac4 = 8'd81;  4'd6:  dac4 = 8'd98;  4'd7:  dac4 = 8'd112;
        4'd8:  dac4 = 8'd143; 4'd9:  dac4 = 8'd157; 4'd10: dac4 = 8'd174; 4'd11: dac4 = 8'd188;
        4'd12: dac4 = 8'd209; 4'd13: dac4 = 8'd224; 4'd14: dac4 = 8'd241; default: dac4 = 8'd255;
    endcase
endfunction

always_ff @(posedge clk) begin
    if (ce_pix) begin
        video_hblank <= hb_d;
        video_vblank <= vb_d;
        video_hs     <= hs_d;
        video_vs     <= vs_d;
        if (hb_d | vb_d) begin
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

// Two SN76489A mixed equally; a slow DC tracker centres the sum
logic [7:0] fdiv = 8'd0;
always_ff @(posedge clk) fdiv <= fdiv + 8'd1;

wire signed [10:0] sn1_snd = sn76489_o[0].sound;
wire signed [10:0] sn2_snd = sn76489_o[1].sound;
wire signed [31:0] sn_x    = (32'(sn1_snd) + 32'(sn2_snd)) <<< 4;
wire signed [47:0] sn_xf   = 48'(sn_x) <<< 16;          // tracker keeps 16 fractional bits, so it settles to zero
logic signed [47:0] dc = 48'sd0;
always_ff @(posedge clk) if (fdiv == 8'd0) dc <= dc + ((sn_xf - dc) >>> 12);

wire signed [31:0] ac = sn_x - 32'(dc >>> 16);
assign audio = ac > 32'sd32767 ? 16'sd32767 : ac < -32'sd32768 ? -16'sd32768 : ac[15:0];

endmodule
