//  Based on MAME hyperspt.cpp, trackfld_a.cpp, konami1.cpp (Chris Hardy, Olivier Galibert, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Hyper Sports / Hyper Olympic '84 board (GX330), also Road Fighter (GX461, roadf = 1): KONAMI-1 main CPU at
// 1.536 MHz (a plain 6809 when rom_dec[1]: roadfu), Z80 sound CPU at 3.58 MHz (14.318 MHz / 4) with an SN76489A
// (14.318 MHz / 8) and an 8-bit R-2R DAC, and on Hyper Sports a VLM5030 on its own 3.58 MHz crystal.
// 2 KB battery RAM at 3800-3FFF.
// The main CPU program (4000-FFFF) comes through a byte port (one cached 8-byte word, variable fetch time) into a
// 512-byte line cache in the board, which also fetches the line after the one in use; while the program byte of the
// current bus cycle is not in the cache, the E / Q enables stop (the E cycle is stretched). The byte at FFFF (reset
// vector low byte; FFFF is also the address of every dead bus cycle) is read once before the CPU starts and kept in a
// register, so dead cycles never wait.
// Video: a 64 x 32 tilemap of 8 x 8 4bpp tiles (512 x 256 px) with a 9-bit X scroll per 8-line row; 48 sprites of
// 16 x 16 4bpp over it, drawn at x and again at x - 256 (so they wrap), sprite 0 on top. Palette PROM 32 x 8, sprite
// lookup PROM (entries 0-15, lookup value 0 = transparent) and char lookup PROM (entries 16-31). Tiles and sprites
// keep bitplanes 0 / 1 in the upper half of their ROM and planes 2 / 3 in the lower half, four pixels per byte.
// Every tile pixel is fetched in its own 8-clock slot, one pixel ahead of the display (tile RAM -> two tile ROM
// bytes -> char lookup PROM -> palette PROM); the sprites of the next line go into a sprite line buffer during the
// current line.
// Board flip (main latch bit 0) turns the tilemap on both axes with the row scroll subtracted instead of added, and
// moves the sprites vertically only (y = Y + 1 instead of 241 - Y, flip Y toggled). CRT flip turns the whole
// picture by 180 degrees.
// Road Fighter: tile code bits 9 / 10 from colour RAM bits 5 / 6 (no tile flip Y), 1536 tiles (codes 1536-2047 wrap
// to 0-511), 256 sprites, ROM halves 0x6000 (tiles) / 0x4000 (sprites) apart, no VLM5030.
//
// RAM pool:
//   block 0  Z80 RAM 4000-4FFF                                       A: Z80
//   block 1  video RAM 2000-27FF                                     A: main CPU   B: tile fetch
//   block 2  colour RAM 2800-2FFF                                    A: main CPU   B: tile fetch
//   block 3  work RAM 3000-37FF                                      A: main CPU
//   block 4  battery RAM 3800-3FFF at 000-7FF                        A: main CPU   B: left to the core (save / load)
//   block 5 / 6  sprite line buffers (index = screen x)              A: sprite engine   B: display read + clear
//   block 7  RAM 1000-10FF at 000-0FF: 000-0BF sprites {attr, Y, code, X}, 0C0-0FF row scroll {low, bit 8}
//                                                                    A: main CPU   B: row scroll + sprite engine
//   block 8  program cache (64 lines x 8 bytes at 000-1FF, tags at 200-23F)  A: fill engine   B: CPU lookup

module hyperspt_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [3:0] rom_dec,        // [1] = plain 6809 set (KONAMI-1 decrypt off: roadfu)
    input  logic        roadf,          // 1 = Road Fighter (variant 22): its tile callback, no VLM5030

    input  logic  [7:0] in0,
    input  logic  [7:0] in1,
    input  logic  [7:0] in2,
    input  logic  [7:0] dsw0,
    input  logic  [7:0] dsw1,
    input  logic  [7:0] dsw2,

    output logic [15:0] rom2_a,     // tiles (Hyper Sports 32K, Road Fighter 48K)
    input  logic  [7:0] rom2_d,
    output logic [14:0] rom0b_a,    // Z80 sound program (Hyper Sports 16K, Road Fighter 8K)
    input  logic  [7:0] rom0b_d,
    output logic [15:0] rom4_a,     // sprites (Hyper Sports 64K, Road Fighter 32K)
    input  logic  [7:0] rom4_d,
    output logic [12:0] vlm_rom_a,  // VLM5030 speech ROM (8K, Hyper Sports)
    input  logic  [7:0] vlm_rom_d,
    output logic        drom_en,        // DDR3 ROM byte port (ddr_rom): main CPU program, index 0 0x40000 + drom_a
    output logic [15:0] drom_a,
    input  logic  [7:0] drom_q,
    input  logic        drom_rdy,       // drom_q is the byte at drom_a (wait for it: hold the CPU clock enables)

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
    output logic  [4:0] prom_pal_a,     // palette PROM (32 x 8)
    input  logic  [7:0] prom_pal_q,
    output logic  [7:0] prom_clut_a,    // char LUT (PROM offset 0x120)
    input  logic  [7:0] prom_clut_q,
    output logic  [7:0] prom_slut_a,    // sprite LUT (PROM offset 0x020)
    input  logic  [7:0] prom_slut_q,

    output logic signed [15:0] audio
);

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [2:0] ph = 3'd0;                              // pixel slot phase; the pixel counter moves at phase 7
always_ff @(posedge clk) ph <= ph + 3'd1;
assign ce_pix = (ph == 3'd7);                       // 6.144 MHz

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
wire z_ce    = snd_tick & ~pause;
wire sn_ce   = snd_tick & snd_half & ~pause;
wire vlm_osc = snd_tick & ~pause & ~roadf;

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
wire vblank_start = line_start && vcnt == 9'd496;   // screen line 240

// Watchdog: a write to 1400 kicks it; about 3 s (182 frames) without a kick resets the board CPUs for a frame
logic       wd_vb = 1'b0;
logic [7:0] wd_cnt = 8'd0;
wire        wd_kick;
wire        wd_rst = wd_cnt == 8'd182;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || (wd_kick && !wd_rst))                   wd_cnt <= 8'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)   wd_cnt <= wd_rst ? 8'd0 : wd_cnt + 8'd1;
end

// the byte at FFFF is read through the program port once after reset, before the CPU runs
logic boot_ok = 1'b0;
wire  cpu_rst = reset | wd_rst | ~boot_ok;

/////////////////////////////  KONAMI-1 main CPU  /////////////////////////////

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di, bus_d;
logic        cpu_rw, cpu_lic;
logic        irq_ff = 1'b0;

assign cpu_a   = m6809_0_o.a;
assign cpu_do  = m6809_0_o.dout;
assign cpu_rw  = m6809_0_o.rw;
assign cpu_lic = m6809_0_o.lic;

wire cs_spr   = cpu_a[15:8]  == 8'h10;              // 1000-10FF sprites, row scroll
wire cs_wdog  = cpu_a[15:7]  == 9'h028;             // 1400 watchdog
wire cs_latch = cpu_a[15:7]  == 9'h029;             // 1480-1487 main latch (LS259)
wire cs_slat  = cpu_a[15:7]  == 9'h02A;             // 1500 sound latch
wire cs_dsw2  = cpu_a[15:7]  == 9'h02C;             // 1600 DSW2
wire cs_in    = cpu_a[15:7]  == 9'h02D;             // 1680-1683 SYSTEM, P1 / P2, P3 / P4, DSW1
wire cs_vid   = cpu_a[15:11] == 5'b0010_0;          // 2000-27FF video RAM
wire cs_col   = cpu_a[15:11] == 5'b0010_1;          // 2800-2FFF colour RAM
wire cs_ram   = cpu_a[15:11] == 5'b0011_0;          // 3000-37FF work RAM
wire cs_nv    = cpu_a[15:11] == 5'b0011_1;          // 3800-3FFF battery RAM
wire cs_rom   = cpu_a[15:14] != 2'b00;              // 4000-FFFF program
wire a_ffff   = &cpu_a;

// Program cache: 64 lines of 8 bytes, direct mapped, in pool block 8: data at 000-1FF (line index = a[8:3]), tags at
// 200-23F ({valid, a[15:9]}). Port B is the CPU's lookup: a data read, then a tag read, alternating every clock; a hit
// needs both read after the address settled, and the tag read after the data read, so the byte belongs to the line
// the tag names (a refill clears the tag before it writes data). Port A is the fill engine: it copies a missing line
// (or, when idle, the line after the one in use) from the byte port: clear the tag, wait for the word, copy its eight
// bytes, write the tag. A program read waits at the last clock of its E cycle until its byte has been in the data
// register for a clock (the CPU's data input is registered once on the way).
wire        prg_rd = cs_rom & cpu_rw & ~a_ffff;
logic  [7:0] ffff_q = 8'h00;
logic  [4:0] cph = 5'd0;
logic        lk_ph = 1'b0;                          // port B: 0 = data read, 1 = tag read
logic  [1:0] lk_n = 2'd0;                           // clocks since the CPU address changed (saturates at 3)
logic  [7:0] lk_d = 8'h00, prg_q = 8'h00;
logic        prg_ok = 1'b0, prg_ok_q = 1'b0;
logic        c_want = 1'b0;                         // the current program read missed: fill its line
logic [12:0] f_used = 13'd0;                        // line of the last program hit (prefetch base)
logic        f_used_v = 1'b0;

wire  [7:0] c_q    = pr_o[8].b_q;
wire        lk_chk = !lk_ph && lk_n[1];             // the tag read of the last clock (after its data read) is valid
wire        lk_hit = lk_chk && c_q == {1'b1, cpu_a[15:9]};
wire        c_miss = lk_chk && !lk_hit && prg_rd && !cpu_rst;
wire        f_take;                                 // the fill engine starts this miss's line
typedef enum logic [2:0] { F_CLR, F_BOOT, F_IDLE, F_PCHK, F_INV, F_WAIT, F_COPY, F_TAG } f_st_t;
f_st_t       f_st = F_CLR;
logic [12:0] f_line = 13'd0;
logic  [2:0] f_k = 3'd0;
logic  [5:0] f_clr = 6'd0;
logic [15:0] f_a = 16'hFFFF;

wire stall  = (cph == 5'd31) & prg_rd & ~prg_ok_q & ~cpu_rst;
wire cpu_go = ~pause & ~stall;
wire fall_q = cpu_go & (cph == 5'd23);              // main CPU E / Q, 1.536 MHz (18.432 / 12) when not waiting
wire fall_e = cpu_go & (cph == 5'd31);

always_ff @(posedge clk) begin
    if (cpu_go) cph <= cph + 5'd1;
    lk_ph <= ~lk_ph;
    if (fall_e)         lk_n <= 2'd0;
    else if (lk_n != 3) lk_n <= lk_n + 2'd1;
    if (lk_ph) lk_d <= c_q;
    if (fall_e) prg_ok <= 1'b0;
    else if (lk_hit) begin
        prg_q  <= lk_d;
        prg_ok <= 1'b1;
        if (prg_rd) begin
            f_used   <= cpu_a[15:3];
            f_used_v <= 1'b1;
        end
    end
    prg_ok_q <= prg_ok & ~fall_e;
    // f_line is the line being filled, or (fill engine idle) one that is present: a miss on it is stale
    if (fall_e || lk_hit || f_take)                 c_want <= 1'b0;
    else if (c_miss && cpu_a[15:3] != f_line)       c_want <= 1'b1;
    if (reset) f_used_v <= 1'b0;
end

assign pr_i[8].b_addr = lk_ph ? {6'd0, 4'b1000, cpu_a[8:3]} : {7'd0, cpu_a[8:0]};
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

wire [12:0] f_next = f_used + 13'd1;
wire        f_pf   = f_used_v && f_used != 13'h1FFF;
assign      f_take = f_st == F_IDLE && c_want;

always_comb begin
    pr_i[8].a_addr = {6'd0, 4'b1000, f_line[5:0]};
    pr_i[8].a_d    = 8'h00;
    pr_i[8].a_we   = 1'b0;
    case (f_st)
        F_CLR:  begin pr_i[8].a_addr = {6'd0, 4'b1000, f_clr}; pr_i[8].a_we = 1'b1; end
        F_IDLE: pr_i[8].a_addr = {6'd0, 4'b1000, f_next[5:0]};
        F_INV:  pr_i[8].a_we = 1'b1;
        F_COPY: begin pr_i[8].a_addr = {7'd0, f_line[5:0], f_k}; pr_i[8].a_d = drom_q; pr_i[8].a_we = drom_rdy; end
        F_TAG:  begin pr_i[8].a_d = {1'b1, f_line[12:6]}; pr_i[8].a_we = 1'b1; end
        default: ;
    endcase
end

always_ff @(posedge clk) begin
    case (f_st)
        F_CLR: begin                                // clear the 64 tags; the byte port fetches FFF8-FFFF meanwhile
            f_clr <= f_clr + 6'd1;
            if (f_clr == 6'd63) f_st <= F_BOOT;
        end
        F_BOOT: if (drom_rdy) begin
            ffff_q  <= drom_q;
            boot_ok <= 1'b1;
            f_st    <= F_IDLE;
        end
        F_IDLE:
            if (c_want) begin
                f_line <= cpu_a[15:3];
                f_st   <= F_INV;
            end else if (f_pf) begin                // read the next line's tag (port A, above)
                f_line <= f_next;
                f_st   <= F_PCHK;
            end
        F_PCHK: f_st <= (pr_o[8].a_q == {1'b1, f_line[12:6]}) ? F_IDLE : F_INV;
        F_INV: begin
            f_a  <= {f_line, 3'd0};
            f_k  <= 3'd0;
            f_st <= F_WAIT;
        end
        F_WAIT: if (drom_rdy) f_st <= F_COPY;
        F_COPY:
            if (!drom_rdy)
                f_st <= F_WAIT;
            else begin
                f_k <= f_k + 3'd1;
                f_a <= {f_line, f_k + 3'd1};
                if (f_k == 3'd7) f_st <= F_TAG;
            end
        F_TAG: f_st <= F_IDLE;
        default: f_st <= F_IDLE;
    endcase
    if (reset) begin
        f_st    <= F_CLR;
        f_clr   <= 6'd0;
        f_a     <= 16'hFFFF;
        boot_ok <= 1'b0;
    end
end

assign drom_en = ~reset;
assign drom_a  = f_a;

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

// opcode fetches (the cycle after LIC, and the byte after a 10 / 11 prefix) are decrypted; vectors are not.
// The unencrypted board (rom_dec[1]) has a plain MC6809E in the CPU socket.
wire  k1_on = ~rom_dec[1];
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

wire wr = fall_e & ~cpu_rw;

logic [10:0] tile_ram_a;
logic  [7:0] vid_cpu_d, col_cpu_d, vid_d, col_d;

assign pr_i[1].a_addr = {5'd0, cpu_a[10:0]};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_vid & wr;
assign vid_cpu_d      = pr_o[1].a_q;
assign pr_i[1].b_addr = {5'd0, tile_ram_a};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d          = pr_o[1].b_q;

assign pr_i[2].a_addr = {5'd0, cpu_a[10:0]};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr;
assign col_cpu_d      = pr_o[2].a_q;
assign pr_i[2].b_addr = {5'd0, tile_ram_a};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d          = pr_o[2].b_q;

assign pr_i[3].a_addr = {5'd0, cpu_a[10:0]};
assign pr_i[3].a_d    = cpu_do;
assign pr_i[3].a_we   = cs_ram & wr;
assign pr_i[3].b_addr = 16'd0;
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;

assign pr_i[4].a_addr = {5'd0, cpu_a[10:0]};
assign pr_i[4].a_d    = cpu_do;
assign pr_i[4].a_we   = cs_nv & wr;
assign pr_i[4].b_addr = 16'd0;
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;

logic [7:0] sbuf_a, sbuf_d;
assign pr_i[7].a_addr = {8'd0, cpu_a[7:0]};
assign pr_i[7].a_d    = cpu_do;
assign pr_i[7].a_we   = cs_spr & wr;
assign pr_i[7].b_addr = {8'd0, sbuf_a};
assign pr_i[7].b_d    = 8'd0;
assign pr_i[7].b_we   = 1'b0;
assign sbuf_d         = pr_o[7].b_q;

// No hiscore table: the world records live in the battery RAM
assign hs_data_out = 8'd0;

logic [7:0] in_d;
always_comb begin
    case (cpu_a[1:0])
        2'd0: in_d = in0;                           // 1680 SYSTEM
        2'd1: in_d = in1;                           // 1681 P1 / P2 buttons (Road Fighter: P1)
        2'd2: in_d = in2;                           // 1682 P3 / P4 buttons (Road Fighter: P2)
        2'd3: in_d = dsw0;                          // 1683 DSW1
    endcase
end

always_comb begin
    if      (cs_rom)  bus_d = a_ffff ? ffff_q : prg_q;
    else if (cs_spr)  bus_d = pr_o[7].a_q;
    else if (cs_vid)  bus_d = vid_cpu_d;
    else if (cs_col)  bus_d = col_cpu_d;
    else if (cs_ram)  bus_d = pr_o[3].a_q;
    else if (cs_nv)   bus_d = pr_o[4].a_q;
    else if (cs_in)   bus_d = in_d;
    else if (cs_dsw2) bus_d = dsw1;
    else              bus_d = 8'h00;
end

// main latch (LS259, address bits 2:0 pick the output, data bit 0 is the value): [0] flip screen, [1] sound CPU IRQ
// on the rising edge, [3] / [4] coin counters (not wired here), [7] IRQ enable; [2], [5], [6] unused
logic       ml_flip = 1'b0, ml_snd = 1'b0, ml_irq_en = 1'b0;
logic [7:0] snd_latch = 8'h00;

assign wd_kick = cs_wdog & wr;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        ml_flip   <= 1'b0;
        ml_snd    <= 1'b0;
        ml_irq_en <= 1'b0;
        snd_latch <= 8'h00;
    end else if (wr) begin
        if (cs_latch && cpu_a[2:0] == 3'd0) ml_flip   <= cpu_do[0];
        if (cs_latch && cpu_a[2:0] == 3'd1) ml_snd    <= cpu_do[0];
        if (cs_latch && cpu_a[2:0] == 3'd7) ml_irq_en <= cpu_do[0];
        if (cs_slat)                        snd_latch <= cpu_do;
    end
end

// vblank IRQ while enabled, held until the enable bit is cleared
always_ff @(posedge clk) begin
    if (cpu_rst || !ml_irq_en)    irq_ff <= 1'b0;
    else if (vblank_start)        irq_ff <= 1'b1;
end

wire gflip = ml_flip;
wire tflip = gflip ^ crt_flip;

/////////////////////////////  Z80 sound CPU, SN76489A, VLM5030, DAC  /////////////////////////////

logic [15:0] z_a;
logic  [7:0] z_do, z_di;
logic        z_m1_n, z_mreq_n, z_iorq_n, z_wr_n, z_rfsh_n;
logic        z_irq = 1'b0, trig_d = 1'b0;

assign z80_1_i.reset_n = ~cpu_rst;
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
wire z_cs_rom = z_mem && z_a[15:14] == 2'd0;        // 0000-3FFF (Road Fighter: 2000-3FFF unpopulated, reads 0)
wire z_cs_ram = z_mem && z_a[15:12] == 4'h4;        // 4000-4FFF
wire z_cs_lat = z_mem && z_a[15:13] == 3'd3;        // 6000 sound latch
wire z_cs_tmr = z_mem && z_a[15:13] == 3'd4;        // 8000 timer
wire z_cs_vd  = z_mem && z_a[15:13] == 3'd5;        // A000 VLM5030 data latch
wire z_cs_vc  = z_mem && z_a[15:13] == 3'd6;        // C000-DFFF VLM5030 pins from the address
wire z_cs_e   = z_mem && z_a[15:13] == 3'd7;        // E000 DAC, E001 SN76489A data latch, E002 SN76489A write

assign rom0b_a = {1'b0, z_a[13:0]};

assign pr_i[0].a_addr = {4'd0, z_a[11:0]};
assign pr_i[0].a_d    = z_do;
assign pr_i[0].a_we   = z_cs_ram & ~z_wr_n;
assign pr_i[0].b_addr = 16'd0;
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;

// 8000: 14.318 MHz / 4096 through 74LS393 counters = Z80 clock / 1024 (two bits), VLM5030 BSY in bit 2
logic [11:0] zcyc = 12'd0;
always_ff @(posedge clk) if (z_ce) zcyc <= zcyc + 12'd1;

always_comb begin
    if      (~z_iorq_n) z_di = 8'hFF;
    else if (z_cs_rom)  z_di = rom0b_d;
    else if (z_cs_ram)  z_di = pr_o[0].a_q;
    else if (z_cs_lat)  z_di = snd_latch;
    else if (z_cs_tmr)  z_di = {5'd0, vlm_o.bsy & ~roadf, zcyc[11:10]};
    else                z_di = 8'h00;
end

wire  z_wr = z_mem & ~z_wr_n;
logic z_wr_d = 1'b0;
always_ff @(posedge clk) z_wr_d <= z_wr;
wire  z_wr_edge = z_wr & ~z_wr_d;

// VLM5030: an LS374 the Z80 writes at A000 drives the data pins; a write in C000-DFFF sets ST from A4 and RST from
// A5 (A3 data enable, A6-A8 output disables: not modelled). Road Fighter has no VLM5030 (those writes do nothing).
logic [7:0] sn_latch = 8'h00, dac = 8'h00, vlm_latch = 8'h00;
logic       sn_wr = 1'b0, vlm_st = 1'b0, vlm_rst = 1'b0;

always_ff @(posedge clk) begin
    sn_wr <= 1'b0;
    if (cpu_rst) begin
        vlm_st  <= 1'b0;
        vlm_rst <= 1'b0;
    end else if (z_wr_edge) begin
        if (z_cs_vd && !roadf) vlm_latch <= z_do;
        if (z_cs_vc && !roadf) begin vlm_st <= z_a[4]; vlm_rst <= z_a[5]; end
        if (z_cs_e)
            case (z_a[1:0])
                2'd0:    dac      <= z_do;
                2'd1:    sn_latch <= z_do;
                2'd2:    sn_wr    <= 1'b1;
                default: ;
            endcase
    end
end

assign sn76489_i.rst  = cpu_rst;
assign sn76489_i.ce   = sn_ce;
assign sn76489_i.wr_n = ~sn_wr;
assign sn76489_i.cs_n = ~sn_wr;
assign sn76489_i.din  = sn_latch;

// The speech ROM drives the VLM data pins while ME is low, the LS374 otherwise; the 64K speech space holds 8K
assign vlm_i.rst   = vlm_rst;
assign vlm_i.oscen = vlm_osc;
assign vlm_i.start = vlm_st;
assign vlm_i.vcu   = 1'b0;
assign vlm_i.d     = vlm_o.me_l ? vlm_latch : (vlm_o.a[15:13] == 3'd0) ? vlm_rom_d : 8'h00;
assign vlm_rom_a   = vlm_o.a[12:0];

/////////////////////////////  Tilemap: one fetch per pixel  /////////////////////////////

// Pixel px = the one after the current one. Screen (x, y) -> tilemap (lx, ly): CRT flip and board flip invert both
// axes; the row scroll is added (subtracted with the board flip); the scroll row is the tilemap row
logic [8:0] scroll = 9'd0;
wire  [7:0] px = hcnt[7:0] + 8'd1;
wire  [7:0] ax = px ^ {8{tflip}};
wire  [7:0] ly = vcnt[7:0] ^ {8{tflip}};
wire  [8:0] lx = gflip ? {1'b0, ax} - scroll : {1'b0, ax} + scroll;

assign tile_ram_a = {ly[7:3], lx[8:3]};

// colour RAM: [7] tile code bit 8, [6] code bit 9, [5] flip y, [4] flip x, [3:0] colour.
// Road Fighter: [6] code bit 10, [5] code bit 9, no flip y.
// Tile ROM: 16 bytes per tile in each half (pixels 0-3 of rows 0-7, then pixels 4-7), upper half 0x4000 (Road
// Fighter 0x6000) above the lower one
wire  [2:0] t_fx  = lx[2:0] ^ {3{col_d[4]}};
wire  [2:0] t_fy  = ly[2:0] ^ {3{col_d[5] & ~roadf}};
wire        rf_hi = col_d[6] & col_d[5];
wire [10:0] t_code = roadf ? {col_d[6] & ~rf_hi, col_d[5] & ~rf_hi, col_d[7], vid_d} : {1'b0, col_d[6], col_d[7], vid_d};
wire [15:0] t_lo  = {1'b0, t_code, t_fx[2], t_fy};
wire [15:0] t_hi  = roadf ? {t_lo[15:13] + 3'd3, t_lo[12:0]} : {2'b01, t_lo[13:0]};

logic [15:0] tile_rom_a, t_hi_a;
logic  [7:0] t_lo_q;
logic  [3:0] t_col;
logic  [1:0] t_xs;
logic  [7:0] clut_a;
assign rom2_a      = tile_rom_a;
assign prom_clut_a = clut_a;

logic       rd_sel;
logic [7:0] lb_q0, lb_q1;
wire  [3:0] lb_q = rd_sel ? lb_q1[3:0] : lb_q0[3:0];
logic [3:0] spr_pix;
logic [4:0] pal_a;

// planes 0 / 1 (pen bits 3 / 2) in the upper-half byte, planes 2 / 3 in the lower; pixel n of four at bits 3-n / 7-n
always_ff @(posedge clk) begin
    case (ph)
        3'd1: begin                                 // tile / colour RAM data -> tile ROM address, lower half
            tile_rom_a <= t_lo;
            t_hi_a     <= t_hi;
            t_xs       <= t_fx[1:0];
            t_col      <= col_d[3:0];
            spr_pix    <= lb_q;
        end
        3'd2: tile_rom_a <= t_hi_a;                 // upper half
        3'd3: t_lo_q <= rom2_d;
        3'd4: clut_a <= {t_col, rom2_d[3 - t_xs], rom2_d[7 - t_xs], t_lo_q[3 - t_xs], t_lo_q[7 - t_xs]};
        3'd6: pal_a  <= (spr_pix != 4'd0) ? {1'b0, spr_pix} : {1'b1, prom_clut_q[3:0]};
        default: ;
    endcase
end

assign prom_pal_a = pal_a;

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite i at 1000 + 4i: attr ([7] flip y, [6] low = flip x, [5] code bit 8, [3:0] colour), Y, code, X.
// Picture position: x = X, y = 241 - Y (Y + 1 with the board flip). Sprite 47 is drawn first, sprite 0 last (on
// top). The row scroll for the current line is read first.
logic       sp_buf;
logic [7:0] lb_wr_a, lb_wr_d;
logic       lb_wr = 1'b0;
wire        clr_now = ph == 3'd2 && hcnt[8];        // px 1-255, then 0 at the line's end (after it was read)

wire wr0 = lb_wr & ~sp_buf, wr1 = lb_wr & sp_buf;

assign pr_i[5].a_addr = {8'd0, lb_wr_a};
assign pr_i[5].a_d    = lb_wr_d;
assign pr_i[5].a_we   = wr0;
assign pr_i[5].b_addr = {8'd0, px};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = clr_now & ~rd_sel;
assign lb_q0 = pr_o[5].b_q;

assign pr_i[6].a_addr = {8'd0, lb_wr_a};
assign pr_i[6].a_d    = lb_wr_d;
assign pr_i[6].a_we   = wr1;
assign pr_i[6].b_addr = {8'd0, px};
assign pr_i[6].b_d    = 8'd0;
assign pr_i[6].b_we   = clr_now & rd_sel;
assign lb_q1 = pr_o[6].b_q;

typedef enum logic [3:0] { SP_IDLE, SC_0, SC_1, SC_2, SC_3, SP_Y0, SP_A0, SP_YD, SP_AD, SP_XD, SP_CD, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [5:0] sp_slot;
logic [4:0] sc_row;
logic [7:0] sc_lo;
logic [7:0] sp_line;
logic [6:0] sp_attr;                // attr [7:5], [3:0]
logic [8:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

// row of this sprite on the next line's picture line
wire [9:0] sp_r   = gflip ? {2'b00, sp_line} - {2'b00, sbuf_d} - 10'd1 : {2'b00, sp_line} + {2'b00, sbuf_d} - 10'd241;
wire [3:0] sp_p   = sp_k[4:1];
wire [3:0] sp_col = sp_attr[5] ? sp_p : ~sp_p;
wire       sp_last = sp_slot == 6'd0;

logic        s_v[2], s_h[2];
logic  [1:0] s_n[2];
logic  [3:0] s_c[2];
logic  [7:0] s_i[2];
logic        q_v[2];
logic  [7:0] q_i[2];
logic  [7:0] lo_byte;
logic [15:0] spr_rom_a;
logic  [7:0] spr_slut_a;

assign rom4_a      = spr_rom_a;
assign prom_slut_a = spr_slut_a;

// sprite ROM: 64 bytes per sprite in each half (rows 0-7 by 4-pixel column, then rows 8-15), upper half 0x8000
// (Road Fighter 0x4000) above the lower one; planes 0 / 1 in the upper half (bits 3-n / 7-n), planes 2 / 3 in the
// lower half
wire [1:0] hn = s_n[1];
wire [3:0] s_pen = {rom4_d[3 - hn], rom4_d[7 - hn], lo_byte[3 - hn], lo_byte[7 - hn]};
wire [5:0] sp_ofs = {sp_row[3], sp_col[3:2], sp_row[2:0]};

always_ff @(posedge clk) begin
    s_v[0]    <= sp_st == SP_PIX;
    s_h[0]    <= sp_k[0];
    s_n[0]    <= sp_col[1:0];
    s_c[0]    <= sp_attr[3:0];
    s_i[0]    <= sp_x + {4'd0, sp_p};
    spr_rom_a <= roadf ? {1'b0, sp_k[0], sp_code[7:0], sp_ofs} : {sp_k[0], sp_code, sp_ofs};
    s_v[1] <= s_v[0]; s_h[1] <= s_h[0]; s_n[1] <= s_n[0]; s_c[1] <= s_c[0]; s_i[1] <= s_i[0];

    if (s_v[1] && !s_h[1]) lo_byte <= rom4_d;
    spr_slut_a <= {s_c[1], s_pen};
    q_v[0] <= s_v[1] && s_h[1];
    q_i[0] <= s_i[1];
    q_v[1] <= q_v[0];
    q_i[1] <= q_i[0];

    // picture x = X + pixel, wrapping at 256 (the copy at X - 256)
    lb_wr   <= q_v[1] && prom_slut_q[3:0] != 4'd0;
    lb_wr_a <= q_i[1] ^ {8{crt_flip}};
    lb_wr_d <= {4'd0, prom_slut_q[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SC_0: begin sbuf_a <= {2'b11, sc_row, 1'b0}; sp_st <= SC_1; end
        SC_1: begin sbuf_a <= {2'b11, sc_row, 1'b1}; sp_st <= SC_2; end
        SC_2: begin sc_lo <= sbuf_d; sp_st <= SC_3; end
        SC_3: begin scroll <= {sbuf_d[0], sc_lo}; sp_st <= SP_Y0; end
        SP_Y0: begin sbuf_a <= {sp_slot, 2'd1}; sp_st <= SP_A0; end
        SP_A0: begin sbuf_a <= {sp_slot, 2'd0}; sp_st <= SP_YD; end
        SP_YD: begin
            if (sp_r[9:4] == 6'd0) begin
                sp_row <= sp_r[3:0];
                sbuf_a <= {sp_slot, 2'd3};
                sp_st  <= SP_AD;
            end else if (sp_last)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 6'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_AD: begin sp_attr <= {sbuf_d[7:5], sbuf_d[3:0]}; sbuf_a <= {sp_slot, 2'd2}; sp_st <= SP_XD; end
        SP_XD: begin sp_x <= sbuf_d; sp_st <= SP_CD; end
        SP_CD: begin
            sp_code <= {sp_attr[4], sbuf_d};
            if (sp_attr[6] ^ gflip) sp_row <= ~sp_row;
            sp_k  <= 5'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 5'd1;
            if (sp_k == 5'd31) begin
                if (sp_last)
                    sp_st <= SP_IDLE;
                else begin
                    sp_slot <= sp_slot - 6'd1;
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
        sp_slot <= 6'd47;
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
wire signed  [9:0] vlm_s = roadf ? 10'sd0 : vlm_o.audio;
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

endmodule
