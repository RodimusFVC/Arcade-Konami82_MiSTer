//  Based on MAME pandoras.cpp (Manuel Abadia, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Pandora's Palace board: 2x 6809 (CPU A, CPU B), Z80 sound CPU with AY-3-8910, 8039 DAC CPU.
// Both 6809s run at 3.072 MHz with their E phases half a cycle apart: each shared RAM block's port A belongs to CPU A
// for the second half of the 16-clock cycle (its access ends on its fall of E) and to CPU B for the first half.
// The tilemap row for the next line goes into a line buffer (rpool 7), the sprites into the sprite line buffers
// (rpool 5 / 6); the mixer reads both. Flip = both screen axes inverted (8-bit): the latch flips the tilemap, the
// CRT flip option tiles and sprites.
//
// RAM pool:  0 (4K) sprite RAM 0000-0FFF   A = CPU A / CPU B by half cycle, B = sprite engine (0800-08FF)
//            1 (2K) video RAM 1400-17FF    A = CPU A / CPU B,                B = tile engine
//            2 (2K) colour RAM 1000-13FF   A = CPU A / CPU B,                B = tile engine
//            3 (2K) shared RAM             A = CPU A 6000-67FF (hiscore while paused), B = CPU B C000-C7FF
//            5 / 6  sprite line buffers, 7 tile line buffers, 8 (1K) Z80 RAM 2000-23FF; 4 unused

module pandoras_board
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

    output logic [14:0] rom0_a,     // sprites
    input  logic  [7:0] rom0_d,
    output logic [14:0] rom0b_a,    // CPU B program E000-FFFF at 6000-7FFF
    input  logic  [7:0] rom0b_d,
    output logic [13:0] rom1_a,     // tiles
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,     // CPU A program 8000-FFFF
    input  logic  [7:0] rom2_d,
    output logic [15:0] rom2b_a,    // Z80 sound program 0000-1FFF
    input  logic  [7:0] rom2b_d,
    output logic [11:0] mcu_rom_a,  // 8039 program
    input  logic  [7:0] mcu_rom_d,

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
    output chip_pool_pkg::m6809_i_t    m6809_1_i,
    input  chip_pool_pkg::m6809_o_t    m6809_1_o,
    output chip_pool_pkg::z80r_i_t     z80_1_i,
    input  chip_pool_pkg::z80r_o_t     z80_1_o,
    output chip_pool_pkg::mcs48_i_t    mcs48_0_i,
    input  chip_pool_pkg::mcs48_o_t    mcs48_0_o,
    output chip_pool_pkg::ay8910_i_t ay_i,
    input  chip_pool_pkg::ay8910_o_t ay_o,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic  [4:0] prom_pal_a,
    input  logic  [7:0] prom_pal_q,
    output logic  [7:0] prom_clut_a,
    input  logic  [7:0] prom_clut_q,
    output logic  [7:0] prom_slut_a,
    input  logic  [7:0] prom_slut_q,

    output logic signed [15:0] audio
);

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

assign ce_pix = (div[2:0] == 3'd7);                 // 6.144 MHz

// The CPU side of a shared block goes back to the CPUs two clocks after pause drops, so no CPU samples hiscore data.
logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);

wire slot_a  = div[3];                              // CPU A owns the shared ports in clocks 8-15, CPU B in 0-7
wire a_fallq = (div[3:0] == 4'd11) & ~pause_x;      // CPU A: 3.072 MHz
wire a_falle = (div[3:0] == 4'd15) & ~pause_x;
wire b_fallq = (div[3:0] == 4'd3)  & ~pause_x;      // CPU B: same rate, half a cycle earlier
wire b_falle = (div[3:0] == 4'd7)  & ~pause_x;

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

// Watchdog: armed by the first kick (CPU A 2001 or CPU B 8000); 180 frames without one resets the board for a
// frame and disarms it until the next kick
logic       wd_vb = 1'b0, wd_on = 1'b0, wd_rst = 1'b0, wd_kick;
logic [7:0] wd_cnt = 8'd0;
wire        wd_frame = ce_pix && raw_vblank && !wd_vb && !pause;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset) begin
        wd_on  <= 1'b0;
        wd_rst <= 1'b0;
        wd_cnt <= 8'd0;
    end else if (wd_kick) begin
        wd_on  <= 1'b1;
        wd_cnt <= 8'd0;
    end else if (wd_frame) begin
        wd_rst <= 1'b0;
        if (wd_on) begin
            if (wd_cnt == 8'd179) begin
                wd_rst <= 1'b1;
                wd_on  <= 1'b0;
                wd_cnt <= 8'd0;
            end else
                wd_cnt <= wd_cnt + 8'd1;
        end
    end
end
wire cpu_rst = reset | wd_rst;

/////////////////////////////  CPU A / CPU B  /////////////////////////////

logic [15:0] a_a, b_a;
logic  [7:0] a_do, b_do, a_di, b_di;
logic        a_rw, b_rw;

logic [7:0] mainlatch = 8'h00;                      // LS259: 0 IRQ A enable, 5 flip, 6 IRQ B enable, 7 CPU B run
logic       irq_a = 1'b0, irq_b = 1'b0, firq_a = 1'b0, firq_b = 1'b0;

assign m6809_0_i.reset_n = ~cpu_rst;
assign m6809_0_i.halt_n  = 1'b1;
// MC6809E E / Q levels (pool m6809_0): each falls on its pulse (a_falle / a_fallq); Q rises 4 clk and E 8 clk after the
// E fall (Q fall to E fall = 4 clk here); a withheld fall holds the level = the cycle stretched (pause, waits)
logic [5:0] eq_c0 = 6'd63;
logic       e_c0_r = 1'b0, q_c0_r = 1'b0;
wire        e_c0 = a_falle ? 1'b0 : (eq_c0 == 6'd7) ? 1'b1 : e_c0_r;
wire        q_c0 = a_fallq ? 1'b0 : (eq_c0 == 6'd3)  ? 1'b1 : q_c0_r;
always_ff @(posedge clk) begin
    e_c0_r <= e_c0;  q_c0_r <= q_c0;
    if (a_falle)               eq_c0 <= 6'd0;
    else if (eq_c0 != 6'd63) eq_c0 <= eq_c0 + 6'd1;
end
assign m6809_0_i.cen4      = 1'b0;
assign m6809_0_i.e         = e_c0;
assign m6809_0_i.q         = q_c0;
assign m6809_0_i.mrdy      = 1'b1;
assign m6809_0_i.dmabreq_n = 1'b1;
assign m6809_0_i.tsc       = 1'b0;
assign m6809_0_i.irq_n   = ~irq_a;
assign m6809_0_i.firq_n  = ~firq_a;
assign m6809_0_i.nmi_n   = 1'b1;
assign m6809_0_i.d       = a_di;
assign a_a  = m6809_0_o.a;
assign a_do = m6809_0_o.dout;
assign a_rw = m6809_0_o.rw;

assign m6809_1_i.reset_n = ~cpu_rst & mainlatch[7];
assign m6809_1_i.halt_n  = 1'b1;
// MC6809E E / Q levels (pool m6809_1): each falls on its pulse (b_falle / b_fallq); Q rises 4 clk and E 8 clk after the
// E fall (Q fall to E fall = 4 clk here); a withheld fall holds the level = the cycle stretched (pause, waits)
logic [5:0] eq_c1 = 6'd63;
logic       e_c1_r = 1'b0, q_c1_r = 1'b0;
wire        e_c1 = b_falle ? 1'b0 : (eq_c1 == 6'd7) ? 1'b1 : e_c1_r;
wire        q_c1 = b_fallq ? 1'b0 : (eq_c1 == 6'd3)  ? 1'b1 : q_c1_r;
always_ff @(posedge clk) begin
    e_c1_r <= e_c1;  q_c1_r <= q_c1;
    if (b_falle)               eq_c1 <= 6'd0;
    else if (eq_c1 != 6'd63) eq_c1 <= eq_c1 + 6'd1;
end
assign m6809_1_i.cen4      = 1'b0;
assign m6809_1_i.e         = e_c1;
assign m6809_1_i.q         = q_c1;
assign m6809_1_i.mrdy      = 1'b1;
assign m6809_1_i.dmabreq_n = 1'b1;
assign m6809_1_i.tsc       = 1'b0;
assign m6809_1_i.irq_n   = ~irq_b;
assign m6809_1_i.firq_n  = ~firq_b;
assign m6809_1_i.nmi_n   = 1'b1;
assign m6809_1_i.d       = b_di;
assign b_a  = m6809_1_o.a;
assign b_do = m6809_1_o.dout;
assign b_rw = m6809_1_o.rw;

wire a_wr = a_falle & ~a_rw;
wire b_wr = b_falle & ~b_rw;

// CPU A: 0000 sprite RAM, 1000 colour, 1400 video, 1800 latch, 1A00 scroll, 1C00 Z80 IRQ, 1E00 sound latch,
//        2000 CPU B FIRQ, 2001 watchdog, 6000-67FF shared RAM, 8000-FFFF ROM (4000-5FFF empty ROM socket)
wire a_spr  = a_a[15:12] == 4'h0;
wire a_col  = a_a[15:10] == 6'b0001_00;
wire a_vid  = a_a[15:10] == 6'b0001_01;
wire a_lat  = a_a[15:9]  == 7'b0001_100;
wire a_scr  = a_a[15:9]  == 7'b0001_101;
wire a_zirq = a_a[15:9]  == 7'b0001_110;
wire a_slat = a_a[15:9]  == 7'b0001_111;
wire a_ctl  = a_a[15:9]  == 7'b0010_000;
wire a_shr  = a_a[15:11] == 5'b0110_0;
wire a_rom  = a_a[15] || a_a[15:13] == 3'b010;

// CPU B: 0000-17FF as CPU A, 1800 DSW1 / latch, 1A00-1A03 SYSTEM P1 P2 DSW3, 1C00 DSW2, 8000 watchdog,
//        A000 CPU A FIRQ, C000-C7FF shared RAM, E000-FFFF ROM
wire b_spr  = b_a[15:12] == 4'h0;
wire b_col  = b_a[15:10] == 6'b0001_00;
wire b_vid  = b_a[15:10] == 6'b0001_01;
wire b_lat  = b_a[15:9]  == 7'b0001_100;
wire b_in   = b_a[15:9]  == 7'b0001_101;
wire b_dsw2 = b_a[15:9]  == 7'b0001_110;
wire b_wdg  = b_a[15:13] == 3'b100;
wire b_firq = b_a[15:13] == 3'b101;
wire b_shr  = b_a[15:11] == 5'b1100_0;
wire b_rom  = b_a[15:13] == 3'b111;

assign rom2_a  = a_a;
assign rom0b_a = {2'b11, b_a[12:0]};

// shared blocks: port A follows the slot owner
wire [11:0] sh_a  = slot_a ? a_a[11:0] : b_a[11:0];
wire  [7:0] sh_d  = slot_a ? a_do : b_do;
wire        sh_we_spr = (a_wr & a_spr) | (b_wr & b_spr);
wire        sh_we_col = (a_wr & a_col) | (b_wr & b_col);
wire        sh_we_vid = (a_wr & a_vid) | (b_wr & b_vid);

logic [11:0] sbuf_a;
logic  [7:0] sbuf_d;
wire  [11:0] ram_spr_aa = sh_a;
assign pr_i[0].a_addr = {4'd0, ram_spr_aa};
assign pr_i[0].a_d    = sh_d;
assign pr_i[0].a_we   = sh_we_spr;
wire  [11:0] ram_spr_ba = sbuf_a;
assign pr_i[0].b_addr = {4'd0, ram_spr_ba};
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;
assign sbuf_d = pr_o[0].b_q;

logic [9:0] tile_ram_a;
logic [7:0] vid_d, col_d;
wire  [9:0] ram_vid_aa = sh_a[9:0];
assign pr_i[1].a_addr = {6'd0, ram_vid_aa};
assign pr_i[1].a_d    = sh_d;
assign pr_i[1].a_we   = sh_we_vid;
wire  [9:0] ram_vid_ba = tile_ram_a;
assign pr_i[1].b_addr = {6'd0, ram_vid_ba};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d = pr_o[1].b_q;

wire  [9:0] ram_col_aa = sh_a[9:0];
assign pr_i[2].a_addr = {6'd0, ram_col_aa};
assign pr_i[2].a_d    = sh_d;
assign pr_i[2].a_we   = sh_we_col;
wire  [9:0] ram_col_ba = tile_ram_a;
assign pr_i[2].b_addr = {6'd0, ram_col_ba};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d = pr_o[2].b_q;

wire        hs_cs = hs_address[15:11] == 5'b0110_0;
wire [10:0] ram_shr_aa = pause ? hs_address[10:0] : a_a[10:0];
assign pr_i[3].a_addr = {5'd0, ram_shr_aa};
assign pr_i[3].a_d    = pause ? hs_data_in : a_do;
assign pr_i[3].a_we   = pause ? hs_cs & hs_write : a_wr & a_shr;
wire [10:0] ram_shr_ba = b_a[10:0];
assign pr_i[3].b_addr = {5'd0, ram_shr_ba};
assign pr_i[3].b_d    = b_do;
assign pr_i[3].b_we   = b_wr & b_shr;
assign hs_data_out = pr_o[3].a_q;

assign pr_i[4] = '0;

always_comb begin
    if      (a_rom) a_di = rom2_d;
    else if (a_spr) a_di = pr_o[0].a_q;
    else if (a_col) a_di = pr_o[2].a_q;
    else if (a_vid) a_di = pr_o[1].a_q;
    else if (a_shr) a_di = pr_o[3].a_q;
    else            a_di = 8'h00;
end

always_comb begin
    if      (b_rom)  b_di = rom0b_d;
    else if (b_spr)  b_di = pr_o[0].a_q;
    else if (b_col)  b_di = pr_o[2].a_q;
    else if (b_vid)  b_di = pr_o[1].a_q;
    else if (b_shr)  b_di = pr_o[3].b_q;
    else if (b_lat)  b_di = dsw0;
    else if (b_dsw2) b_di = dsw1;
    else if (b_in)   case (b_a[1:0])
                         2'd0: b_di = in0;
                         2'd1: b_di = in1;
                         2'd2: b_di = in2;
                         2'd3: b_di = dsw2;
                     endcase
    else             b_di = 8'h00;
end

/////////////////////////////  Main latch, interrupts, sound writes  /////////////////////////////

logic [7:0] scroll_y = 8'h00;
logic [7:0] sound_latch = 8'h00;
logic       z80_trig = 1'b0;
logic       firq_old_a = 1'b0, firq_old_b = 1'b0;

assign wd_kick = (a_wr && a_ctl && a_a[0]) || (b_wr && b_wdg);

always_ff @(posedge clk) begin
    z80_trig <= 1'b0;
    if (cpu_rst) begin
        mainlatch  <= 8'h00;
        firq_old_a <= 1'b0;
        firq_old_b <= 1'b0;
        firq_a     <= 1'b0;
        firq_b     <= 1'b0;
    end else begin
        if (a_wr) begin
            if (a_lat)  mainlatch[a_a[2:0]] <= a_do[0];
            if (a_scr)  scroll_y <= a_do;
            if (a_zirq) z80_trig <= 1'b1;
            if (a_slat) sound_latch <= a_do;
            if (a_ctl && !a_a[0]) begin                             // 2000: CPU B FIRQ on a 0 -> non-zero write
                if (!firq_old_b && a_do != 8'd0) firq_b <= 1'b1;
                firq_old_b <= a_do != 8'd0;
            end
        end
        if (b_wr) begin
            if (b_lat)  mainlatch[b_a[2:0]] <= b_do[0];
            if (b_firq) begin                                       // A000: CPU A FIRQ, same rule
                if (!firq_old_a && b_do != 8'd0) firq_a <= 1'b1;
                firq_old_a <= b_do != 8'd0;
            end
        end
        // FIRQ is held until the CPU fetches the FIRQ vector
        if (a_falle && a_rw && a_a == 16'hFFF6) firq_a <= 1'b0;
        if (b_falle && b_rw && b_a == 16'hFFF6) firq_b <= 1'b0;
    end
end

always_ff @(posedge clk) begin
    if (cpu_rst || !mainlatch[0]) irq_a <= 1'b0;
    else if (vblank_start)        irq_a <= 1'b1;
    if (cpu_rst || !mainlatch[6]) irq_b <= 1'b0;
    else if (vblank_start)        irq_b <= 1'b1;
end

// The flip latch turns the tilemap only (the program places the sprites for either orientation); the CRT flip
// option turns both
wire flip   = mainlatch[5] ^ crt_flip;
wire flip_s = crt_flip;

/////////////////////////////  Tilemap: next line into the tile line buffer  /////////////////////////////

// 32 x 32 tiles, whole-layer vertical scroll. Colour RAM: [3:0] colour, [4] code bit 8, [5] category,
// [6] flip x, [7] flip y. Line buffer entry = {category, char lookup value}; halves by line parity.
logic       bg_run = 1'b0;
logic       bg_buf;
logic [7:0] bg_ty;
logic [8:0] bg_x;

wire [7:0] bg_sx = bg_x[7:0] ^ {8{flip}};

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
    if (bg_run) begin
        bg_x <= bg_x + 9'd1;
        if (bg_x == 9'd255) bg_run <= 1'b0;
    end
    if (line_start) begin
        bg_ty  <= ((vcnt[7:0] + 8'd1) ^ {8{flip}}) + scroll_y;
        bg_buf <= ~vcnt[0];
        bg_x   <= 9'd0;
        bg_run <= 1'b1;
    end

    // tile index -> video / colour RAM -> tile ROM -> char lookup PROM -> line buffer
    a_v  <= bg_run;
    a_x  <= bg_x[7:0];
    a_px <= bg_sx[2:0];
    tile_ram_a <= {bg_ty[7:3], bg_sx[7:3]};

    b_v <= a_v; b_x <= a_x; b_px <= a_px;

    c_v   <= b_v;
    c_x   <= b_x;
    c_lo  <= c_fx[0];
    c_col <= col_d[3:0];
    c_cat <= col_d[5];
    tile_rom_a <= {col_d[4], vid_d, c_fy, c_fx[2:1]};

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
wire [8:0] bgbuf_aa = bgw_a;
assign pr_i[7].a_addr = {7'd0, bgbuf_aa};
assign pr_i[7].a_d    = bgw_d;
assign pr_i[7].a_we   = bgw_we;
wire [8:0] bgbuf_ba = bg_rd_a;
assign pr_i[7].b_addr = {7'd0, bgbuf_ba};
assign pr_i[7].b_d    = 8'd0;
assign pr_i[7].b_we   = 1'b0;
assign bg_q = pr_o[7].b_q;

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite RAM 0800-08FF: 64 x {y, x, code, attr}; screen y = 240 - byte 0; attr [3:0] colour, [6] = 0 mirror x,
// [7] = 0 mirror y (the ROM holds each sprite mirrored both ways). Later sprites cover earlier ones; x past 255 is cut.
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

wire [7:0] lbuf0_aa = clr0 ? clr_a : lb_wr_a;
assign pr_i[5].a_addr = {8'd0, lbuf0_aa};
assign pr_i[5].a_d    = clr0 ? 8'h00 : lb_wr_d;
assign pr_i[5].a_we   = clr0 | wr0;
wire [7:0] lbuf0_ba = lb_rd_a;
assign pr_i[5].b_addr = {8'd0, lbuf0_ba};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = 1'b0;
assign lb_q0 = pr_o[5].b_q;

wire [7:0] lbuf1_aa = clr1 ? clr_a : lb_wr_a;
assign pr_i[6].a_addr = {8'd0, lbuf1_aa};
assign pr_i[6].a_d    = clr1 ? 8'h00 : lb_wr_d;
assign pr_i[6].a_we   = clr1 | wr1;
wire [7:0] lbuf1_ba = lb_rd_a;
assign pr_i[6].b_addr = {8'd0, lbuf1_ba};
assign pr_i[6].b_d    = 8'd0;
assign pr_i[6].b_we   = 1'b0;
assign lb_q1 = pr_o[6].b_q;

wire [7:0] lb_q = rd_sel ? lb_q1 : lb_q0;

typedef enum logic [3:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_A3, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [5:0] sp_slot;
logic [7:0] sp_line;
logic [7:0] sp_attr;
logic [7:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

wire [7:0] sp_dy = sp_line + sbuf_d - 8'd240;         // line - (240 - y)
wire [3:0] sp_u  = sp_attr[6] ? ~sp_k[3:0] : sp_k[3:0];
wire [3:0] sp_v  = sp_attr[7] ? ~sp_row : sp_row;

logic       p_v[2], q_v[2];
logic       p_lo[2];
logic [3:0] p_col[2];
logic [8:0] p_x[2], q_x[2];
logic [14:0] spr_rom_a;
logic [7:0] spr_slut_a;

assign rom0_a      = spr_rom_a;
assign prom_slut_a = spr_slut_a;

wire [3:0] p_pen = p_lo[1] ? rom0_d[3:0] : rom0_d[7:4];

always_ff @(posedge clk) begin
    p_v[0]    <= sp_st == SP_PIX;
    p_lo[0]   <= sp_u[0];
    p_col[0]  <= sp_attr[3:0];
    p_x[0]    <= {1'b0, sp_x} + {5'd0, sp_k[3:0]};
    spr_rom_a <= {sp_code, sp_v, sp_u[3:1]};
    p_v[1] <= p_v[0]; p_lo[1] <= p_lo[0]; p_col[1] <= p_col[0]; p_x[1] <= p_x[0];
    spr_slut_a <= {p_col[1], p_pen};
    q_v[0] <= p_v[1];
    q_x[0] <= p_x[1];
    q_v[1] <= q_v[0];
    q_x[1] <= q_x[0];
    lb_wr   <= q_v[1] && !q_x[1][8] && prom_slut_q[3:0] != 4'd0;
    lb_wr_a <= q_x[1][7:0] ^ {8{flip_s}};
    lb_wr_d <= {4'd0, prom_slut_q[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin sbuf_a <= {4'b1000, sp_slot, 2'd0}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_dy[7:4] == 4'd0) begin
                sp_row <= sp_dy[3:0];
                sbuf_a <= {4'b1000, sp_slot, 2'd1};
                sp_st  <= SP_A0;
            end else if (sp_slot == 6'd63)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot + 6'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin sbuf_a <= {4'b1000, sp_slot, 2'd2}; sp_st <= SP_A1; end
        SP_A1: begin sp_x <= sbuf_d; sbuf_a <= {4'b1000, sp_slot, 2'd3}; sp_st <= SP_A2; end
        SP_A2: begin sp_code <= sbuf_d; sp_st <= SP_A3; end
        SP_A3: begin
            sp_attr <= sbuf_d;
            sp_k    <= 5'd0;
            sp_st   <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 5'd1;
            if (sp_k == 5'd15) begin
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
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{flip_s}};
        sp_buf  <= ~vcnt[0];
        sp_slot <= 6'd0;
        sp_st   <= SP_Y0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Category 0 tiles cover the sprites (every pixel), category 1 tiles sit under them. Palette 00-0F sprites, 10-1F tiles.
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic [4:0] pal_a;

wire       bg_cat = bg_q[4];
wire [3:0] bg_lut = bg_q[3:0];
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
                if (!bg_cat || sp_lut == 4'd0) pal_a <= {1'b1, bg_lut};
                else                           pal_a <= {1'b0, sp_lut};
                mix_st <= 3'd3;
            end
            3'd3: mix_st <= 3'd0;
            default: mix_st <= 3'd0;
        endcase
    end
end

assign prom_pal_a = pal_a;

// Palette PROM: [2:0] red 1K / 470 / 220, [5:3] green same, [7:6] blue 470 / 220 (1K pull-down on each gun)
function automatic [7:0] dac3(input [2:0] b);
    case (b)
        3'd0: dac3 = 8'd0;   3'd1: dac3 = 8'd33;  3'd2: dac3 = 8'd71;  3'd3: dac3 = 8'd104;
        3'd4: dac3 = 8'd151; 3'd5: dac3 = 8'd184; 3'd6: dac3 = 8'd222; 3'd7: dac3 = 8'd255;
    endcase
endfunction

function automatic [7:0] dac2(input [1:0] b);
    case (b)
        2'd0: dac2 = 8'd0;  2'd1: dac2 = 8'd80;  2'd2: dac2 = 8'd171; 2'd3: dac2 = 8'd251;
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
            video_r <= dac3(prom_pal_q[2:0]);
            video_g <= dac3(prom_pal_q[5:3]);
            video_b <= dac2(prom_pal_q[7:6]);
        end
    end
end

/////////////////////////////  Sound board: Z80, AY-3-8910, 8039 + DAC  /////////////////////////////

// Z80 and AY at 14.318 MHz / 8, 8039 at 14.318 MHz / 2
logic [25:0] acc = 26'd0;
logic        ce_snd = 1'b0;
always_ff @(posedge clk) begin
    if (acc >= 26'd49152000 - 26'd1789773) begin
        acc    <= acc + 26'd1789773 - 26'd49152000;
        ce_snd <= 1'b1;
    end else begin
        acc    <= acc + 26'd1789773;
        ce_snd <= 1'b0;
    end
end
wire snd_ce = ce_snd & ~pause;

logic [25:0] acc8 = 26'd0;
logic        ce_8039 = 1'b0;
always_ff @(posedge clk) begin
    if (acc8 >= 26'd49152000 - 26'd7159091) begin
        acc8    <= acc8 + 26'd7159091 - 26'd49152000;
        ce_8039 <= ~pause;
    end else begin
        acc8    <= acc8 + 26'd7159091;
        ce_8039 <= 1'b0;
    end
end

logic [15:0] z_a;
logic  [7:0] z_do, z_di;
logic        z_m1_n, z_mreq_n, z_iorq_n, z_rd_n, z_wr_n, z_rfsh_n;
logic        z_irq = 1'b0;

assign z80_1_i.reset_n = ~cpu_rst;
assign z80_1_i.ce      = snd_ce;
assign z80_1_i.wait_n  = 1'b1;
assign z80_1_i.int_n   = ~z_irq;
assign z80_1_i.nmi_n   = 1'b1;
assign z80_1_i.di      = z_di;
assign z_a      = z80_1_o.a;
assign z_do     = z80_1_o.dout;
assign z_m1_n   = z80_1_o.m1_n;
assign z_mreq_n = z80_1_o.mreq_n;
assign z_iorq_n = z80_1_o.iorq_n;
assign z_rd_n   = z80_1_o.rd_n;
assign z_wr_n   = z80_1_o.wr_n;
assign z_rfsh_n = z80_1_o.rfsh_n;

// CPU A's 1C00 write raises the Z80 IRQ (IM 1); the acknowledge cycle drops it
always_ff @(posedge clk) begin
    if (cpu_rst)                  z_irq <= 1'b0;
    else if (z80_trig)            z_irq <= 1'b1;
    else if (~z_m1_n & ~z_iorq_n) z_irq <= 1'b0;
end

// 0000-1FFF ROM, 2000-23FF RAM, 4000 sound latch, 6000 / 6002 AY address / data, 6001 AY read,
// 8000 8039 IRQ, A000 latch to the 8039
wire z_mem   = ~z_mreq_n & z_rfsh_n;
wire zs_rom  = z_mem && z_a[15:13] == 3'b000;
wire zs_ram  = z_mem && z_a[15:13] == 3'b001;
wire zs_lat  = z_mem && z_a[15:13] == 3'b010;
wire zs_ay   = z_mem && z_a[15:13] == 3'b011;
wire zs_mirq = z_mem && z_a[15:13] == 3'b100;
wire zs_lat2 = z_mem && z_a[15:13] == 3'b101;

assign rom2b_a = {3'b000, z_a[12:0]};

wire [9:0] ram_z_aa = z_a[9:0];
assign pr_i[8].a_addr = {6'd0, ram_z_aa};
assign pr_i[8].a_d    = z_do;
assign pr_i[8].a_we   = zs_ram & ~z_wr_n;
assign pr_i[8].b_addr = 16'd0;
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

// AY port A = 8039 status (P2 bit 5), port B = Z80 clock / 512 (4 bits)
logic [12:0] tdiv = 13'd0;
always_ff @(posedge clk) if (snd_ce) tdiv <= tdiv + 13'd1;

logic       mcu_status;
logic [7:0] ay_a, ay_b, ay_c;

// Channel level for the mixer: the chip's legacy-curve value (-4096..12288, 32768 = 1.0) with its idle level removed,
// 0..255 (volume 15 = 256, clamped).
function automatic [7:0] ay_lvl(input signed [15:0] cv);
    logic [15:0] u;
    begin
        u = cv + 16'sd4096;
        ay_lvl = u[14] ? 8'd255 : u[13:6];
    end
endfunction

assign ay_i.rst    = reset;
assign ay_i.ce     = snd_ce;
assign ay_i.sel    = 1'b1;
assign ay_i.bc2    = 1'b1;
assign ay_i.bdir   = zs_ay & ~z_wr_n;
assign ay_i.bc1    = zs_ay & ((~z_wr_n & ~z_a[1]) | ~z_rd_n);
assign ay_i.din    = z_do;
assign ay_i.ioa_in = {7'd0, mcu_status};
assign ay_i.iob_in = {4'd0, tdiv[12:9]};
assign ay_i.ym = 1'b0;
assign ay_a = ay_lvl(ay_o.ch_val[15:0]);
assign ay_b = ay_lvl(ay_o.ch_val[31:16]);
assign ay_c = ay_lvl(ay_o.ch_val[47:32]);

always_comb begin
    if      (zs_rom)             z_di = rom2b_d;
    else if (zs_ram)             z_di = pr_o[8].a_q;
    else if (zs_lat)             z_di = sound_latch;
    else if (zs_ay && z_a[0])    z_di = ay_o.dout;
    else                         z_di = 8'h00;
end

logic [7:0] latch2 = 8'h00;
logic       mcu_irq = 1'b0;
logic [7:0] mcu_p1, mcu_p2;
logic       z_wr_d = 1'b0;

// 8039 IRQ: the Z80's 8000 write sets it, P2 bit 7 low holds it clear
always_ff @(posedge clk) begin
    z_wr_d <= ~z_wr_n;
    if (cpu_rst) begin
        latch2  <= 8'h00;
        mcu_irq <= 1'b0;
    end else begin
        if (~z_wr_n & ~z_wr_d & zs_lat2) latch2 <= z_do;
        if (~mcu_p2[7])                        mcu_irq <= 1'b0;
        else if (~z_wr_n & ~z_wr_d & zs_mirq)  mcu_irq <= 1'b1;
    end
end

assign mcu_status = mcu_p2[5];
assign mcu_rom_a  = mcs48_0_o.pmem_a;

assign mcs48_0_i.reset_n = ~cpu_rst;
assign mcs48_0_i.xtal_en = ce_8039;
assign mcs48_0_i.int_n   = ~mcu_irq;
assign mcs48_0_i.t0      = 1'b0;
assign mcs48_0_i.t1      = 1'b0;
assign mcs48_0_i.p1_in   = 8'hFF;
assign mcs48_0_i.p2_in   = 8'hFF;
assign mcs48_0_i.db      = latch2;
assign mcs48_0_i.pmem_d  = mcu_rom_d;
assign mcu_p1 = mcs48_0_o.p1;
assign mcu_p2 = mcs48_0_o.p2;

/////////////////////////////  Audio  /////////////////////////////

// AY channels (0.4 each) and the 8039's 8-bit R-2R DAC (0.12) mixed, low-passed (~15 kHz, two poles) against
// aliasing of the AY's highest tones, then a slow DC tracker centres it
logic [2:0] fdiv = 3'd0;
logic       f_ce = 1'b0;
always_ff @(posedge clk) begin
    f_ce <= 1'b0;
    if (ce_snd) begin
        fdiv <= fdiv + 3'd1;
        f_ce <= (fdiv == 3'd7);
    end
end

localparam [13:0] AY_K = 14'd6;    // AY channel level weight (0.40 route level)
logic [13:0] mix = 14'd0;
always_ff @(posedge clk)
    mix <= AY_K * ({6'd0, ay_a} + {6'd0, ay_b} + {6'd0, ay_c}) + 14'd3 * {6'd0, mcu_p1};

logic [29:0] lp1 = 30'd0, lp2 = 30'd0;
wire  signed [30:0] lp1_d = $signed({1'b0, mix, 16'd0}) - $signed({1'b0, lp1});
wire  signed [30:0] lp2_d = $signed({1'b0, lp1}) - $signed({1'b0, lp2});
wire  signed [47:0] lp1_p = lp1_d * $signed(17'sd22564);
wire  signed [47:0] lp2_p = lp2_d * $signed(17'sd22564);
always_ff @(posedge clk) if (f_ce) begin
    lp1 <= lp1 + 30'(lp1_p >>> 16);
    lp2 <= lp2 + 30'(lp2_p >>> 16);
end

logic [29:0] dc_avg = 30'd0;
wire  signed [30:0] dc_diff = $signed({1'b0, lp2}) - $signed({1'b0, dc_avg});
always_ff @(posedge clk) if (f_ce) dc_avg <= dc_avg + 30'(dc_diff >>> 12);

wire signed [31:0] ac = (32'($signed({1'b0, lp2})) - 32'($signed({1'b0, dc_avg}))) >>> 14;   // ~mix x 4
assign audio = ac > 32'sd32767 ? 16'sd32767 : ac < -32'sd32768 ? -16'sd32768 : ac[15:0];

endmodule
