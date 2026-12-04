//  Based on MAME trackfld.cpp, trackfld_a.cpp, konami1.cpp (Chris Hardy, Olivier Galibert, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Track & Field / Hyper Olympic board: KONAMI-1 main CPU at 1.536 MHz (a plain 6809 when rom_dec[1]: trackfldu;
// program ROM data lines D6 / D7 swapped when rom_dec[2]: trackfldnz),
// Z80 sound CPU at 3.58 MHz (14.318 MHz / 4) with an SN76489A (14.318 MHz / 8), a VLM5030 on its own 3.58 MHz
// crystal and an 8-bit R-2R DAC. 2 KB battery RAM at 2800-2FFF.
// Video: a 64 x 32 tilemap of 8 x 8 4bpp tiles (512 x 256 px) with a 9-bit X scroll per 8-line row; 32 sprites of
// 16 x 16 4bpp over it, drawn at x and again at x - 256 (so they wrap), sprite 0 on top. Palette PROM 32 x 8, sprite
// lookup PROM (entries 0-15, lookup value 0 = transparent) and char lookup PROM (entries 16-31).
// Every tile pixel is fetched in its own 8-clock slot (tile RAM -> tile ROM -> char lookup PROM -> palette PROM);
// the sprites of the next line go into a sprite line buffer during the current line.
// Board flip (main latch bit 0) turns the tilemap on both axes with the row scroll subtracted instead of added, and
// moves the sprites vertically only (y = Y + 1 instead of 241 - Y, flip Y toggled; the game mirrors sprite X itself).
// CRT flip turns the whole picture by 180 degrees.
// game 1: Yie Ar Kung-Fu conversion (plain 6809, no sound CPU: SN76489A at 1.536 MHz and the VLM5030 written by the
// 6809 at 0000-0003, VLM BSY read at 0000; NMI on lines 16, 48 .. 240 behind latch Q2; DSW3 at 1300; sprite code bit 8 =
// attribute bit 0, 64K sprite ROM, 16K tile ROM). game 2: Reaktor (Z80 main CPU at 3.072 MHz on the pool z80_0, every
// main CPU address + 8000: ROM 0000-7FFF, I/O 9000-9283, RAM 9800-9FFF and A800-ABFF, 1 KB battery RAM AC00-AFFF,
// video B000-BFFF; vblank IRQ on INT; Track & Field sound board).
//
// RAM pool:
//   block 1  video RAM 3000-37FF                                     A: main CPU   B: tile fetch
//   block 2  colour RAM 3800-3FFF                                    A: main CPU   B: tile fetch
//   block 3  RAM 1800-1FFF: 000-03F sprite {attr, Y}, 040-05F scroll, 400-43F sprite {X, code}, 440-45F scroll bit 8
//                                                                    A: main CPU   B: row scroll + sprite engine
//   block 0  Reaktor RAM A800-ABFF                                   A: main CPU   B: unused
//   block 4  battery RAM 2800-2FFF at 000-7FF (Reaktor AC00-AFFF at 000-3FF)  A: main CPU   B: unused (save / load)
//   block 5 / 6  sprite line buffers (index = screen x)              A: sprite engine   B: display read + clear
//   block 8  Z80 RAM 4000-43FF (mirrored to 5FFF)                    A: Z80
//   block 7 unused

module trackfld_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,
    input  logic  [1:0] game,           // 0 Track & Field / Hyper Olympic, 1 Yie Ar Kung-Fu conversion, 2 Reaktor

    input  logic  [3:0] rom_dec,        // [1] = plain 6809 set (KONAMI-1 decrypt off), [2] = program ROM D6 / D7 swapped

    input  logic  [7:0] in0,
    input  logic  [7:0] in1,
    input  logic  [7:0] in2,
    input  logic  [7:0] dsw0,
    input  logic  [7:0] dsw1,
    input  logic  [7:0] dsw2,

    output logic [14:0] rom0_a,     // tiles (gfx2, 24K)
    input  logic  [7:0] rom0_d,
    output logic [15:0] rom2_a,     // main program 6000-FFFF (Reaktor: Z80 0000-7FFF at 8000-FFFF)
    input  logic  [7:0] rom2_d,
    output logic [15:0] rom2b_a,    // Z80 sound program 0000-1FFF
    input  logic  [7:0] rom2b_d,
    output logic [15:0] rom4_a,     // sprites (gfx1, 32K)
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
    output chip_pool_pkg::z80r_i_t     z80_0_i,
    input  chip_pool_pkg::z80r_o_t     z80_0_o,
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

wire [2:0] ph = div[2:0];                           // pixel slot phase; the pixel counter moves at phase 7
assign ce_pix = (ph == 3'd7);                       // 6.144 MHz
wire   fall_q = (div == 5'd23) & ~pause;            // main CPU E / Q, 1.536 MHz (18.432 / 12)
wire   fall_e = (div == 5'd31) & ~pause;

// 14.31818 MHz / 4 = 3.579545 MHz (Z80; the VLM5030's own crystal has the same value): 49.152 / 3.579545 as
// 9830400 / 715909; the SN76489A runs at half that
logic [23:0] acc = 24'd0;
logic        snd_tick = 1'b0, snd_half = 1'b0;
always_ff @(posedge clk) begin
    if (acc >= 24'd9830400 - 24'd715909) begin
        acc      <= acc + 24'd715909 - 24'd9830400;
        snd_tick <= 1'b1;
    end else begin
        acc      <= acc + 24'd715909;
        snd_tick <= 1'b0;
    end
    if (snd_tick) snd_half <= ~snd_half;
end
wire ye      = game == 2'd1;                   // Yie Ar Kung-Fu conversion
wire rk      = game == 2'd2;                   // Reaktor
wire z_ce    = snd_tick & ~pause;
wire sn_ce   = ye ? fall_e : snd_tick & snd_half & ~pause;   // Yie Ar: 18.432 MHz / 12
wire vlm_osc = snd_tick & ~pause;
wire zm_ce   = div[3:0] == 4'd15 && !pause;    // Reaktor main Z80, 3.072 MHz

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
// screen line 240; Yie Ar / Reaktor: as the next pixel opens the line
wire vblank_start = (game == 2'd0 ? line_start : ce_pix && hcnt == 9'd255) && vcnt == 9'd496;
wire nmi_line     = ce_pix && hcnt == 9'd255 && vcnt[8] && vcnt[4:0] == 5'h10;   // Yie Ar 16V: lines 16, 48 .. 240

// Watchdog: a write to 1000-107F kicks it; about 3 s (182 frames) without a kick resets the board CPUs for a frame
logic       wd_vb = 1'b0;
logic [7:0] wd_cnt = 8'd0;
wire        wd_kick;
wire        wd_rst = wd_cnt == 8'd182;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || (wd_kick && !wd_rst))                   wd_cnt <= 8'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)   wd_cnt <= wd_rst ? 8'd0 : wd_cnt + 8'd1;
end
// Yie Ar / Reaktor: 3 s exactly (147,456,000 clocks) after reset or the last kick, then a 64-clock reset (Reaktor's
// first boot waits for it)
logic [27:0] wdt = 28'd0;
logic  [5:0] wdt_hold = 6'd0;
wire         wdt_rst = wdt_hold != 6'd0;
always_ff @(posedge clk) begin
    if (reset || wd_kick || wdt_rst) wdt <= 28'd0;
    else if (!pause)                 wdt <= wdt + 28'd1;
    if (reset)                       wdt_hold <= 6'd0;
    else if (wdt == 28'd147455999)   wdt_hold <= 6'd63;
    else if (wdt_hold != 6'd0)       wdt_hold <= wdt_hold - 6'd1;
end
wire cpu_rst = reset | (game == 2'd0 ? wd_rst : wdt_rst);

/////////////////////////////  KONAMI-1 main CPU  /////////////////////////////

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di, bus_d;
logic        cpu_rw, cpu_lic;
logic        irq_ff = 1'b0, nmi_ff = 1'b0;

assign m6809_0_i.reset_n = ~(cpu_rst | rk);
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
assign m6809_0_i.nmi_n   = ~nmi_ff;
assign m6809_0_i.d       = cpu_di;
assign cpu_a   = m6809_0_o.a;
assign cpu_do  = m6809_0_o.dout;
assign cpu_rw  = m6809_0_o.rw;
assign cpu_lic = m6809_0_o.lic;

// opcode fetches (the cycle after LIC, and the byte after a 10 / 11 prefix) are decrypted; vectors are not.
// The unencrypted board (rom_dec[1]) has a plain MC6809E in the CPU socket.
wire  k1_on = ~rom_dec[1] & ~ye;
// The NZ board (rom_dec[2]) has the program ROMs' D6 and D7 lines crossed: every program ROM byte, opcode or data.
wire [7:0] prg_d = rom_dec[2] ? {rom2_d[6], rom2_d[7], rom2_d[5:0]} : rom2_d;
logic lic_q = 1'b0, pfx_q = 1'b0;
wire  op_fetch = k1_on && ((lic_q && cpu_a[15:4] != 12'hFFF) || pfx_q);

function automatic [7:0] k1_key(input [1:0] a31);
    case (a31)
        2'b00: k1_key = 8'h22;
        2'b01: k1_key = 8'h82;
        2'b10: k1_key = 8'h28;
        2'b11: k1_key = 8'h88;
    endcase
endfunction

assign cpu_di = op_fetch ? bus_d ^ k1_key({cpu_a[3], cpu_a[1]}) : bus_d;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        lic_q <= 1'b0;
        pfx_q <= 1'b0;
    end else if (fall_e) begin
        lic_q <= cpu_lic;
        pfx_q <= op_fetch && (cpu_di == 8'h10 || cpu_di == 8'h11);
    end
end

wire cs_wdog  = cpu_a[15:7]  == 9'h020;             // 1000-107F watchdog
wire cs_latch = cpu_a[15:7]  == 9'h021;             // 1080-10FF main latch (LS259)
wire cs_slat  = cpu_a[15:7]  == 9'h022;             // 1100-117F sound latch
wire cs_dsw2  = cpu_a[15:7]  == 9'h024;             // 1200-127F DSW2
wire cs_in    = cpu_a[15:7]  == 9'h025;             // 1280-12FF SYSTEM, IN0, IN1, DSW1
wire cs_ram   = cpu_a[15:11] == 5'b0001_1;          // 1800-1FFF RAM, sprites, scroll
wire cs_nv    = cpu_a[15:11] == 5'b0010_1;          // 2800-2FFF battery RAM
wire cs_vid   = cpu_a[15:11] == 5'b0011_0;          // 3000-37FF video RAM
wire cs_col   = cpu_a[15:11] == 5'b0011_1;          // 3800-3FFF colour RAM
wire cs_rom   = cpu_a[15:13] >= 3'd3;               // 6000-FFFF
wire cs_yio   = ye && cpu_a[15:2] == 14'd0;         // Yie Ar 0000-0003: SN latch / BSY, SN strobe, VLM control, VLM data
wire cs_dsw3  = ye && cpu_a[15:7] == 9'h026;        // Yie Ar 1300-137F DSW3

wire wr = fall_e & ~cpu_rw;

// Reaktor main Z80: the same devices at + 8000, no mirrors
logic [15:0] zm_a;
logic  [7:0] zm_do, zm_di;
assign zm_a  = z80_0_o.a;
assign zm_do = z80_0_o.dout;
wire  zm_mem  = ~z80_0_o.mreq_n & z80_0_o.rfsh_n;
wire  zm_wr   = zm_mem & ~z80_0_o.wr_n & ~pause;
logic zm_wr_d = 1'b0;
always_ff @(posedge clk) zm_wr_d <= zm_wr;
wire  zm_wre  = zm_wr & ~zm_wr_d;
wire  r_wdog  = zm_mem && zm_a == 16'h9000;
wire  r_latch = zm_mem && zm_a[15:3] == 13'h1210;    // 9080-9087
wire  r_slat  = zm_mem && zm_a == 16'h9100;
wire  r_dsw2  = zm_mem && zm_a == 16'h9200;
wire  r_in    = zm_mem && zm_a[15:2] == 14'h24A0;    // 9280-9283
wire  r_ram   = zm_mem && zm_a[15:11] == 5'b1001_1;  // 9800-9FFF
wire  r_ram2  = zm_mem && zm_a[15:10] == 6'b1010_10; // A800-ABFF
wire  r_nv    = zm_mem && zm_a[15:10] == 6'b1010_11; // AC00-AFFF
wire  r_vid   = zm_mem && zm_a[15:11] == 5'b1011_0;  // B000-B7FF
wire  r_col   = zm_mem && zm_a[15:11] == 5'b1011_1;  // B800-BFFF
wire  r_rom   = zm_mem && !zm_a[15];                 // 0000-7FFF

assign rom2_a = rk ? {1'b1, zm_a[14:0]} : cpu_a;

// main CPU side of the RAM ports: address, data, RAM write (6809 one clock; Z80 for the length of WR), I/O write
wire [15:0] ma      = rk ? zm_a : cpu_a;
wire  [7:0] mdo     = rk ? zm_do : cpu_do;
wire        m_vid   = rk ? r_vid : cs_vid;
wire        m_col   = rk ? r_col : cs_col;
wire        m_ram   = rk ? r_ram : cs_ram;
wire        m_nv    = rk ? r_nv : cs_nv;
wire        m_wr    = rk ? zm_wr : wr;
wire        m_iow   = rk ? zm_wre : wr;
wire        m_wdog  = rk ? r_wdog : cs_wdog;
wire        m_latch = rk ? r_latch : cs_latch;
wire        m_slat  = rk ? r_slat : cs_slat & ~ye;

logic [10:0] tile_ram_a;
logic  [7:0] vid_cpu_d, col_cpu_d, vid_d, col_d;

assign pr_i[1].a_addr = {5'd0, ma[10:0]};
assign pr_i[1].a_d    = mdo;
assign pr_i[1].a_we   = m_vid & m_wr;
assign vid_cpu_d      = pr_o[1].a_q;
assign pr_i[1].b_addr = {5'd0, tile_ram_a};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d          = pr_o[1].b_q;

assign pr_i[2].a_addr = {5'd0, ma[10:0]};
assign pr_i[2].a_d    = mdo;
assign pr_i[2].a_we   = m_col & m_wr;
assign col_cpu_d      = pr_o[2].a_q;
assign pr_i[2].b_addr = {5'd0, tile_ram_a};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d          = pr_o[2].b_q;

logic [10:0] sbuf_a;
logic  [7:0] ram_cpu_d, sbuf_d;
assign pr_i[3].a_addr = {5'd0, ma[10:0]};
assign pr_i[3].a_d    = mdo;
assign pr_i[3].a_we   = m_ram & m_wr;
assign ram_cpu_d      = pr_o[3].a_q;
assign pr_i[3].b_addr = {5'd0, sbuf_a};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign sbuf_d         = pr_o[3].b_q;

logic [7:0] nv_cpu_d;
assign pr_i[4].a_addr = {5'd0, rk ? {1'b0, zm_a[9:0]} : cpu_a[10:0]};
assign pr_i[4].a_d    = mdo;
assign pr_i[4].a_we   = m_nv & m_wr;
assign nv_cpu_d       = pr_o[4].a_q;
assign pr_i[4].b_addr = 16'd0;
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;

// No hiscore table: the world records live in the battery RAM
assign hs_data_out = 8'd0;

logic [7:0] in_d;
always_comb begin
    case (cpu_a[1:0])
        2'd0: in_d = in0;                           // 1280 SYSTEM
        2'd1: in_d = in1;                           // 1281 IN0 (players 1 / 2)
        2'd2: in_d = in2;                           // 1282 IN1 (players 3 / 4)
        2'd3: in_d = dsw0;                          // 1283 DSW1
    endcase
end

always_comb begin
    if      (cs_rom)  bus_d = prg_d;
    else if (cs_ram)  bus_d = ram_cpu_d;
    else if (cs_nv)   bus_d = nv_cpu_d;
    else if (cs_vid)  bus_d = vid_cpu_d;
    else if (cs_col)  bus_d = col_cpu_d;
    else if (cs_in)   bus_d = in_d;
    else if (cs_dsw2) bus_d = dsw1;
    else if (cs_yio)  bus_d = {7'd0, vlm_o.bsy};
    else if (cs_dsw3) bus_d = dsw2;
    else              bus_d = 8'h00;
end

// Reaktor RAM A800-ABFF
assign pr_i[0].a_addr = {6'd0, zm_a[9:0]};
assign pr_i[0].a_d    = zm_do;
assign pr_i[0].a_we   = rk & r_ram2 & zm_wr;
assign pr_i[0].b_addr = 16'd0;
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;

// Reaktor Z80 read data; interrupt acknowledge reads FF (no vector on the bus), the I/O ports read 0
wire [7:0] zm_in_d = zm_a[1:0] == 2'd0 ? in0 : zm_a[1:0] == 2'd1 ? in1 : zm_a[1:0] == 2'd2 ? in2 : dsw0;
always_comb begin
    if      (~z80_0_o.iorq_n) zm_di = z80_0_o.m1_n ? 8'h00 : 8'hFF;
    else if (r_rom)           zm_di = rom2_d;
    else if (r_ram)           zm_di = ram_cpu_d;
    else if (r_ram2)          zm_di = pr_o[0].a_q;
    else if (r_nv)            zm_di = nv_cpu_d;
    else if (r_vid)           zm_di = vid_cpu_d;
    else if (r_col)           zm_di = col_cpu_d;
    else if (r_in)            zm_di = zm_in_d;
    else if (r_dsw2)          zm_di = dsw1;
    else                      zm_di = 8'h00;
end

assign z80_0_i.reset_n = ~(cpu_rst | ~rk);
assign z80_0_i.ce      = zm_ce;
assign z80_0_i.wait_n  = 1'b1;
assign z80_0_i.int_n   = ~(irq_ff & rk);
assign z80_0_i.nmi_n   = 1'b1;
assign z80_0_i.di      = zm_di;

// main latch (LS259, address bits 2:0 pick the output, data bit 0 is the value): [0] flip screen, [1] sound CPU IRQ
// on the rising edge, [2] NMI enable (Yie Ar), [3] / [4] coin counters (not wired here), [7] IRQ enable; [5], [6] unused
logic       ml_flip = 1'b0, ml_snd = 1'b0, ml_irq_en = 1'b0, ml_nmi_en = 1'b0;
logic [7:0] snd_latch = 8'h00;

assign wd_kick = m_wdog & m_iow;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        ml_flip   <= 1'b0;
        ml_snd    <= 1'b0;
        ml_irq_en <= 1'b0;
        ml_nmi_en <= 1'b0;
        snd_latch <= 8'h00;
    end else if (m_iow) begin
        if (m_latch && ma[2:0] == 3'd0)       ml_flip   <= mdo[0];
        if (m_latch && ma[2:0] == 3'd1)       ml_snd    <= mdo[0];
        if (m_latch && ma[2:0] == 3'd2 && ye) ml_nmi_en <= mdo[0];
        if (m_latch && ma[2:0] == 3'd7)       ml_irq_en <= mdo[0];
        if (m_slat)                           snd_latch <= mdo;
    end
end

// vblank IRQ while enabled, held until the enable bit is cleared; Yie Ar NMI the same way on the 16V lines
always_ff @(posedge clk) begin
    if (cpu_rst || !ml_irq_en)    irq_ff <= 1'b0;
    else if (vblank_start)        irq_ff <= 1'b1;

    if (cpu_rst || !ml_nmi_en)    nmi_ff <= 1'b0;
    else if (nmi_line)            nmi_ff <= 1'b1;
end

wire gflip = ml_flip;
wire tflip = gflip ^ crt_flip;

/////////////////////////////  Z80 sound CPU, SN76489A, VLM5030, DAC  /////////////////////////////

logic [15:0] z_a;
logic  [7:0] z_do, z_di;
logic        z_m1_n, z_mreq_n, z_iorq_n, z_rd_n, z_wr_n, z_rfsh_n;
logic        z_irq = 1'b0, trig_d = 1'b0;

assign z80_1_i.reset_n = ~(cpu_rst | ye);
assign z80_1_i.ce      = z_ce;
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

// main latch bit 1 rising edge raises the Z80 IRQ (IM 1) until the CPU acknowledges it
always_ff @(posedge clk) begin
    trig_d <= ml_snd;
    if (cpu_rst)                       z_irq <= 1'b0;
    else if (ml_snd & ~trig_d)         z_irq <= 1'b1;
    else if (~z_m1_n & ~z_iorq_n)      z_irq <= 1'b0;
end

wire z_mem    = ~z_mreq_n & z_rfsh_n;
wire z_cs_rom = z_mem && z_a[15:13] == 3'd0;        // 0000-1FFF (2000-3FFF unpopulated, reads 0)
wire z_cs_ram = z_mem && z_a[15:13] == 3'd2;        // 4000-43FF, mirrored to 5FFF
wire z_cs_lat = z_mem && z_a[15:13] == 3'd3;        // 6000 sound latch
wire z_cs_tmr = z_mem && z_a[15:13] == 3'd4;        // 8000 timer
wire z_cs_snl = z_mem && z_a[15:13] == 3'd5;        // A000 SN76489A data latch
wire z_cs_sns = z_mem && z_a[15:13] == 3'd6;        // C000 SN76489A strobe (write or read)
wire z_cs_e   = z_mem && z_a[15:13] == 3'd7;        // E000 DAC, E002 VLM BSY, E003 VLM ST / RST, E004 VLM data

assign rom2b_a = z_a;

assign pr_i[8].a_addr = {6'd0, z_a[9:0]};
assign pr_i[8].a_d    = z_do;
assign pr_i[8].a_we   = z_cs_ram & ~z_wr_n;
assign pr_i[8].b_addr = 16'd0;
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

// 8000: 14.318 MHz / 4096 through 74LS393 counters = Z80 clock / 1024, low 4 bits
logic [13:0] zcyc = 14'd0;
always_ff @(posedge clk) if (z_ce) zcyc <= zcyc + 14'd1;

always_comb begin
    if      (~z_iorq_n)                      z_di = 8'hFF;
    else if (z_cs_rom)                       z_di = rom2b_d;
    else if (z_cs_ram)                       z_di = pr_o[8].a_q;
    else if (z_cs_lat)                       z_di = snd_latch;
    else if (z_cs_tmr)                       z_di = {4'h0, zcyc[13:10]};
    else if (z_cs_sns)                       z_di = 8'hFF;
    else if (z_cs_e && z_a[2:0] == 3'd2)     z_di = {3'b000, vlm_o.bsy, 4'h0};
    else                                     z_di = 8'h00;
end

wire  z_wr = z_mem & ~z_wr_n;
wire  z_rd = z_mem & ~z_rd_n;
logic z_wr_d = 1'b0, z_rd_d = 1'b0;
always_ff @(posedge clk) begin
    z_wr_d <= z_wr;
    z_rd_d <= z_rd;
end
wire z_wr_edge = z_wr & ~z_wr_d;
wire z_rd_edge = z_rd & ~z_rd_d;

// VLM5030 ST / RST come from address lines A8 / A9 of a write to E003 (A7 = data enable, ignored), the data bus
// from an LS374 the Z80 writes at E004
logic [7:0] sn_latch = 8'h00, dac = 8'h00, vlm_latch = 8'h00;
logic       sn_wr = 1'b0, vlm_st = 1'b0, vlm_rst = 1'b0;

always_ff @(posedge clk) begin
    sn_wr <= 1'b0;
    if (cpu_rst) begin
        vlm_st  <= 1'b0;
        vlm_rst <= 1'b0;
    end else begin
        if (z_wr_edge & z_cs_snl)                sn_latch <= z_do;
        if ((z_wr_edge | z_rd_edge) & z_cs_sns)  sn_wr <= 1'b1;
        if (wr & cs_yio)                                    // Yie Ar: the 6809 drives the SN76489A and the VLM5030
            case (cpu_a[1:0])
                2'd0: sn_latch <= cpu_do;
                2'd1: sn_wr    <= 1'b1;
                2'd2: begin vlm_st <= cpu_do[1]; vlm_rst <= cpu_do[2]; end
                2'd3: vlm_latch <= cpu_do;
            endcase
        if (z_wr_edge & z_cs_e)
            case (z_a[2:0])
                3'd0:    dac <= z_do;
                3'd3:    begin vlm_st <= z_a[8]; vlm_rst <= z_a[9]; end
                3'd4:    vlm_latch <= z_do;
                default: ;
            endcase
    end
end

assign sn76489_i.rst  = cpu_rst;
assign sn76489_i.ce   = sn_ce;
assign sn76489_i.wr_n = ~sn_wr;
assign sn76489_i.cs_n = ~sn_wr;
assign sn76489_i.din  = sn_latch;

// The speech ROM drives the VLM data pins while ME is low, the LS374 otherwise
assign vlm_i.rst   = vlm_rst;
assign vlm_i.oscen = vlm_osc;
assign vlm_i.start = vlm_st;
assign vlm_i.vcu   = 1'b0;
assign vlm_i.d     = vlm_o.me_l ? vlm_latch : vlm_rom_d;
assign vlm_rom_a   = vlm_o.a[12:0];

/////////////////////////////  Tilemap: one fetch per pixel  /////////////////////////////

// Screen (x, y) -> tilemap (lx, ly): CRT flip and board flip invert both axes; the row scroll is added
// (subtracted with the board flip); the scroll row is the tilemap row
logic [8:0] scroll = 9'd0;
wire  [7:0] ax = hcnt[7:0] ^ {8{tflip}};
wire  [7:0] ly = vcnt[7:0] ^ {8{tflip}};
wire  [8:0] lx = gflip ? {1'b0, ax} - scroll : {1'b0, ax} + scroll;

assign tile_ram_a = {ly[7:3], lx[8:3]};

logic [14:0] tile_rom_a;
logic  [3:0] t_col;
logic        t_lo;
logic  [7:0] clut_a;
assign rom0_a      = tile_rom_a;
assign prom_clut_a = clut_a;

// colour RAM: [7:6] tile code bits 9:8, [5] flip y, [4] flip x, [3:0] colour
wire [2:0] t_fx = lx[2:0] ^ {3{col_d[4]}};
wire [2:0] t_fy = ly[2:0] ^ {3{col_d[5]}};

logic       rd_sel;
logic [7:0] lb_q0, lb_q1;
wire  [3:0] lb_q = rd_sel ? lb_q1[3:0] : lb_q0[3:0];
logic [3:0] spr_pix;
logic [4:0] pal_a;

always_ff @(posedge clk) begin
    case (ph)
        3'd1: begin                                 // tile / colour RAM data -> tile ROM address
            tile_rom_a <= {col_d[7] & ~ye, col_d[6], vid_d, t_fy, t_fx[2:1]};   // Yie Ar: 512 tiles
            t_lo       <= t_fx[0];
            t_col      <= col_d[3:0];
            spr_pix    <= lb_q;
        end
        3'd3: clut_a <= {t_col, t_lo ? rom0_d[3:0] : rom0_d[7:4]};
        3'd5: pal_a  <= (spr_pix != 4'd0) ? {1'b0, spr_pix} : {1'b1, prom_clut_q[3:0]};
        default: ;
    endcase
end

assign prom_pal_a = pal_a;

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite i (offs = 2i): 1800 + offs = attr ([7] flip y, [6] low = flip x, [3:0] colour), 1801 + offs = Y,
// 1C00 + offs = X, 1C01 + offs = code. Picture position: x = X - 1, y = 241 - Y (Y + 1 with the board flip).
// Sprite 31 is drawn first, sprite 0 last (on top). The row scroll for the current line is read first.
logic       sp_buf;
logic [7:0] lb_wr_a, lb_wr_d;
logic       lb_wr = 1'b0;
wire        clr_now = ph == 3'd2 && !raw_hblank;
wire  [7:0] lb_rd_a = hcnt[7:0];

wire wr0 = lb_wr & ~sp_buf, wr1 = lb_wr & sp_buf;

assign pr_i[5].a_addr = {8'd0, lb_wr_a};
assign pr_i[5].a_d    = lb_wr_d;
assign pr_i[5].a_we   = wr0;
assign pr_i[5].b_addr = {8'd0, lb_rd_a};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = clr_now & ~rd_sel;
assign lb_q0 = pr_o[5].b_q;

assign pr_i[6].a_addr = {8'd0, lb_wr_a};
assign pr_i[6].a_d    = lb_wr_d;
assign pr_i[6].a_we   = wr1;
assign pr_i[6].b_addr = {8'd0, lb_rd_a};
assign pr_i[6].b_d    = 8'd0;
assign pr_i[6].b_we   = clr_now & rd_sel;
assign lb_q1 = pr_o[6].b_q;

typedef enum logic [3:0] { SP_IDLE, SC_0, SC_1, SC_2, SC_3, SP_Y0, SP_A0, SP_YD, SP_AD, SP_XD, SP_CD, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [4:0] sp_slot;
logic [4:0] sc_row;
logic [7:0] sc_lo;
logic [7:0] sp_line;
logic [5:0] sp_attr;                // attr [7:6], [3:0]
logic [7:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

// row of this sprite on the next line's picture line
wire [9:0] sp_r   = gflip ? {2'b00, sp_line} - {2'b00, sbuf_d} - 10'd1 : {2'b00, sp_line} + {2'b00, sbuf_d} - 10'd241;
wire [3:0] sp_p   = sp_k[4:1];
wire [3:0] sp_col = sp_attr[4] ? sp_p : ~sp_p;

logic        s_v[2], s_h[2];
logic  [1:0] s_n[2];
logic  [3:0] s_c[2];
logic  [8:0] s_i[2];
logic        q_v[2];
logic  [8:0] q_i[2];
logic  [7:0] lo_byte;
logic [14:0] spr_rom_a;
logic  [7:0] spr_slut_a;

logic        spr_c8;                // Yie Ar: sprite code bit 8 = attribute bit 0 (64K ROM, halves at 32K)
assign rom4_a      = ye ? {spr_rom_a[14], spr_c8, spr_rom_a[13:0]} : {1'b0, spr_rom_a};
assign prom_slut_a = spr_slut_a;

// sprite ROM: planes 3 / 2 in the upper half (bits 3-n / 7-n), planes 1 / 0 in the lower half
wire [1:0] hn = s_n[1];
wire [3:0] s_pen = {rom4_d[3 - hn], rom4_d[7 - hn], lo_byte[3 - hn], lo_byte[7 - hn]};

always_ff @(posedge clk) begin
    s_v[0]    <= sp_st == SP_PIX;
    s_h[0]    <= sp_k[0];
    s_n[0]    <= sp_col[1:0];
    s_c[0]    <= sp_attr[3:0];
    s_i[0]    <= {1'b0, sp_x} + {5'd0, sp_p} - 9'd1;
    spr_rom_a <= {sp_k[0], sp_code, sp_row[3], sp_col[3:2], sp_row[2:0]};
    spr_c8    <= sp_attr[0];
    s_v[1] <= s_v[0]; s_h[1] <= s_h[0]; s_n[1] <= s_n[0]; s_c[1] <= s_c[0]; s_i[1] <= s_i[0];

    if (s_v[1] && !s_h[1]) lo_byte <= rom4_d;
    spr_slut_a <= {s_c[1], s_pen};
    q_v[0] <= s_v[1] && s_h[1];
    q_i[0] <= s_i[1];
    q_v[1] <= q_v[0];
    q_i[1] <= q_i[0];

    // picture x = X - 1 + pixel, wrapping at 256; the pixel at x = -1 is off screen
    lb_wr   <= q_v[1] && q_i[1] != 9'h1FF && prom_slut_q[3:0] != 4'd0;
    lb_wr_a <= q_i[1][7:0] ^ {8{crt_flip}};
    lb_wr_d <= {4'd0, prom_slut_q[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SC_0: begin sbuf_a <= {6'b000010, sc_row}; sp_st <= SC_1; end
        SC_1: begin sbuf_a <= {6'b100010, sc_row}; sp_st <= SC_2; end
        SC_2: begin sc_lo <= sbuf_d; sp_st <= SC_3; end
        SC_3: begin scroll <= {sbuf_d[0], sc_lo}; sp_st <= SP_Y0; end
        SP_Y0: begin sbuf_a <= {5'b00000, sp_slot, 1'b1}; sp_st <= SP_A0; end
        SP_A0: begin sbuf_a <= {5'b00000, sp_slot, 1'b0}; sp_st <= SP_YD; end
        SP_YD: begin
            if (sp_r[9:4] == 6'd0) begin
                sp_row <= sp_r[3:0];
                sbuf_a <= {5'b10000, sp_slot, 1'b0};
                sp_st  <= SP_AD;
            end else if (sp_slot == 5'd0)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 5'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_AD: begin sp_attr <= {sbuf_d[7:6], sbuf_d[3:0]}; sbuf_a <= {5'b10000, sp_slot, 1'b1}; sp_st <= SP_XD; end
        SP_XD: begin sp_x <= sbuf_d; sp_st <= SP_CD; end
        SP_CD: begin
            sp_code <= sbuf_d;
            if (sp_attr[5] ^ gflip) sp_row <= ~sp_row;
            sp_k  <= 5'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 5'd1;
            if (sp_k == 5'd31) begin
                if (sp_slot == 5'd0)
                    sp_st <= SP_IDLE;
                else begin
                    sp_slot <= sp_slot - 5'd1;
                    sp_st   <= SP_Y0;
                end
            end
        end
        default: sp_st <= SP_IDLE;
    endcase

    if (line_start) begin
        sc_row  <= ly[7:3];
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{crt_flip}};
        sp_buf  <= ~vcnt[0];
        sp_slot <= 5'd31;
        sp_st   <= SC_0;
    end
end

/////////////////////////////  Palette and output  /////////////////////////////

// Palette PROM: [2:0] red (1k, 470, 220), [5:3] green (same), [7:6] blue (470, 220), 1k pull-down
function automatic [7:0] dac_rg(input [2:0] b);
    case (b)
        3'd0: dac_rg = 8'd0;   3'd1: dac_rg = 8'd33;  3'd2: dac_rg = 8'd71;  3'd3: dac_rg = 8'd104;
        3'd4: dac_rg = 8'd151; 3'd5: dac_rg = 8'd184; 3'd6: dac_rg = 8'd222; 3'd7: dac_rg = 8'd255;
    endcase
endfunction

function automatic [7:0] dac_b(input [1:0] b);
    case (b)
        2'd0: dac_b = 8'd0;  2'd1: dac_b = 8'd80;  2'd2: dac_b = 8'd171;  2'd3: dac_b = 8'd251;
    endcase
endfunction

always_ff @(posedge clk) begin
    if (ce_pix) begin
        rd_sel       <= vcnt[0];
        video_hblank <= raw_hblank;
        video_vblank <= raw_vblank;
        video_hs     <= raw_hs;
        video_vs     <= raw_vs;
        if (raw_hblank | raw_vblank) begin
            video_r <= 8'd0;
            video_g <= 8'd0;
            video_b <= 8'd0;
        end else begin
            video_r <= dac_rg(prom_pal_q[2:0]);
            video_g <= dac_rg(prom_pal_q[5:3]);
            video_b <= dac_b(prom_pal_q[7:6]);
        end
    end
end

/////////////////////////////  Audio  /////////////////////////////

// SN76489A and VLM5030 at gain 1, the R-2R DAC at 0.4, summed in eighths of an SN76489A step:
// SN x 8 (+-8160), VLM x 32 (+-16384, its full scale = the PSG's), DAC x 51 (0.4 x 2040 / 255 steps = 6.4 / step),
// then x 2 and a slow DC tracker (16 fractional bits, rounded, so silence settles to exactly 0)
wire signed [10:0] sn_s  = sn76489_o.sound;
wire signed  [9:0] vlm_s = vlm_o.audio;
wire        [13:0] dac_w = {dac, 5'd0} + {1'b0, dac, 4'd0} + {5'd0, dac, 1'b0} + {6'd0, dac};
wire signed [17:0] mix   = (18'(sn_s) <<< 3) + (18'(vlm_s) <<< 5) + $signed({4'd0, dac_w});
wire signed [19:0] mix_x = 20'(mix) <<< 1;

logic [7:0] fdiv = 8'd0;
always_ff @(posedge clk) fdiv <= fdiv + 8'd1;

wire  signed [35:0] mix_f = 36'(mix_x) <<< 16;
logic signed [35:0] dc = 36'sd0;
always_ff @(posedge clk) if (fdiv == 8'd0) dc <= dc + ((mix_f - dc) >>> 12);

wire signed [35:0] dc_rs = dc + 36'sd32768;           // rounded: [15:0] are the dropped fraction
wire signed [19:0] dc_r  = dc_rs[35:16];
wire signed [20:0] mix_w = {mix_x[19], mix_x};       // sign-extended (no cast after a minus: Quartus 17)
wire signed [20:0] dc_w  = {dc_r[19], dc_r};
wire signed [20:0] ac    = mix_w - dc_w;
assign audio = ac > 21'sd32767 ? 16'sd32767 : ac < -21'sd32768 ? -16'sd32768 : ac[15:0];

assign pr_i[7] = '0;

endmodule
