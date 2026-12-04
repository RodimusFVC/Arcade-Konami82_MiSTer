//  Based on MAME megazone.cpp, konami1.cpp (Chris Hardy, Olivier Galibert, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Mega Zone board: KONAMI-1 main CPU (1.536 MHz), Z80 sound CPU (3.072 MHz, also reads the inputs and DIPs),
// AY-3-8910 (1.79 MHz) with RC filters per channel, 8039 DAC CPU (7.16 MHz) fed by the Z80's sound latch.
// 288 x 224 raster: a 256 x 256 tilemap with one X / Y scroll value, sprites over it, and a fixed 6-column panel
// (score / credits, the second video RAM page) drawn over both at the left edge (right edge when flipped).
// Every pixel is fetched in its own 8-clock slot (tile RAM -> tile ROM -> char lookup PROM -> palette PROM); the
// sprites of the next line go into a sprite line buffer during the current line.
// Board flip (main latch bit 5) mirrors the tilemap and the panel (287 - x, 255 - y) and moves the sprites by
// (-11, +2) without mirroring them; CRT flip turns the whole picture by 180 degrees.
//
// RAM pool:
//   block 1  video RAM 2000-27FF (page 0 = tilemap, page 1 = panel)  A: main CPU / hiscore   B: pixel fetch
//   block 2  colour RAM 2800-2FFF (same pages)                       A: main CPU             B: pixel fetch
//   block 3  sprite RAM 3000-33FF (256 x {attr, y, code, x})         A: main CPU             B: sprite engine
//   block 4  shared RAM 3800-3FFF (main) = E000-E7FF (Z80)           A: main CPU / hiscore   B: Z80
//   block 5 / 6  sprite line buffers (index = sprite x + pixel)      A: sprite engine        B: display read + clear
//   blocks 0, 7, 8 unused

module megazone_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [7:0] in0,            // IN0 (coins, starts, service)
    input  logic  [7:0] in1,            // IN1 (player 1)
    input  logic  [7:0] in2,            // IN2 (player 2)
    input  logic  [7:0] dsw0,           // DSW1 (coinage)
    input  logic  [7:0] dsw1,           // DSW2
    input  logic  [7:0] dsw2,           // unused

    output logic [14:0] rom0_a,     // sprites
    input  logic  [7:0] rom0_d,
    output logic [13:0] rom1_a,     // tiles
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,     // KONAMI-1 program 6000-FFFF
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

wire [2:0] ph = div[2:0];                           // pixel slot phase; the pixel counter moves at phase 7
assign ce_pix = (ph == 3'd7);                       // 6.144 MHz
wire   fall_q = (div == 5'd23) & ~pause;            // KONAMI-1 E / Q, 1.536 MHz
wire   fall_e = (div == 5'd31) & ~pause;
wire   z_ce   = (div[3:0] == 4'd15) & ~pause;       // Z80 3.072 MHz

// 14.31818 MHz-derived enables: AY 1.79 MHz (14.318 / 8), 8039 7.16 MHz (14.318 / 2)
logic [25:0] ay_acc = 26'd0;
logic        ay_ce_raw = 1'b0;
always_ff @(posedge clk) begin
    if (ay_acc >= 26'd49152000 - 26'd1789773) begin
        ay_acc    <= ay_acc + 26'd1789773 - 26'd49152000;
        ay_ce_raw <= 1'b1;
    end else begin
        ay_acc    <= ay_acc + 26'd1789773;
        ay_ce_raw <= 1'b0;
    end
end
wire ay_ce = ay_ce_raw & ~pause;

logic [25:0] mcu_acc = 26'd0;
logic        mcu_ce = 1'b0;
always_ff @(posedge clk) begin
    if (mcu_acc >= 26'd49152000 - 26'd7159091) begin
        mcu_acc <= mcu_acc + 26'd7159091 - 26'd49152000;
        mcu_ce  <= ~pause;
    end else begin
        mcu_acc <= mcu_acc + 26'd7159091;
        mcu_ce  <= 1'b0;
    end
end

// 384 x 264 at 6.144 MHz: hcnt 224-511 = screen x 0-287, vcnt 256-511 = screen y 0-255 (visible 16-239)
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
wire [8:0] hs_on  = 9'd160 + {{4{h_adj[3]}}, h_adj, 1'b0};
wire [8:0] vs_on  = v_adj[3] ? 9'd268 + {{5{1'b1}}, v_adj} : 9'd4 + {5'd0, v_adj};
wire [8:0] vs_beg = (vs_on >= 9'd264) ? vs_on - 9'd264 : vs_on;
wire [9:0] vs_dist = (v_line >= vs_beg) ? {1'b0, v_line - vs_beg} : {1'b0, v_line} + 10'd264 - {1'b0, vs_beg};

wire raw_hblank = hcnt < 9'd224;
wire raw_vblank = (vcnt < 9'd272) || (vcnt >= 9'd496);
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

wire line_start   = ce_pix && hcnt == 9'd128;
wire vblank_start = line_start && vcnt == 9'd496;   // screen line 240

// Watchdog: off until the first kick (main 0800 or Z80 C001), then about 3 s (182 frames) without a kick resets
// the board CPUs for one frame
logic       wd_vb = 1'b0, wd_kick, wd_en = 1'b0;
logic [7:0] wd_cnt = 8'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset) begin
        wd_en  <= 1'b0;
        wd_cnt <= 8'd0;
    end else if (wd_kick) begin
        wd_en  <= 1'b1;
        wd_cnt <= 8'd0;
    end else if (ce_pix && raw_vblank && !wd_vb && !pause && wd_en) begin
        if (wd_cnt == 8'd182) begin
            wd_en  <= 1'b0;
            wd_cnt <= 8'd0;
        end else
            wd_cnt <= wd_cnt + 8'd1;
    end
end
wire wd_rst  = wd_cnt == 8'd182;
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

// opcode fetches (the cycle after LIC, and the byte after a 10 / 11 prefix) are decrypted; vectors are not
logic lic_q = 1'b0, pfx_q = 1'b0;
wire  op_fetch = (lic_q && cpu_a[15:4] != 12'hFFF) || pfx_q;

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

wire cs_latch = cpu_a[15:11] == 5'b0000_0;          // 0000-0007 main latch (LS259)
wire cs_wdog  = cpu_a[15:11] == 5'b0000_1;          // 0800 watchdog
wire cs_scry  = cpu_a[15:11] == 5'b0001_0;          // 1000 scroll (horizontal)
wire cs_scrx  = cpu_a[15:11] == 5'b0001_1;          // 1800 scroll (vertical)
wire cs_vid   = cpu_a[15:11] == 5'b0010_0;          // 2000-27FF video RAM
wire cs_col   = cpu_a[15:11] == 5'b0010_1;          // 2800-2FFF colour RAM
wire cs_spr   = cpu_a[15:10] == 6'b0011_00;         // 3000-33FF sprite RAM
wire cs_shr   = cpu_a[15:11] == 5'b0011_1;          // 3800-3FFF shared RAM
wire cs_rom   = cpu_a[15:14] != 2'b00;              // 4000-FFFF (4000-5FFF empty)

assign rom2_a = cpu_a;

wire wr = fall_e & ~cpu_rw;

// hiscore: video RAM page 1 (2446-249E) and shared RAM (3B08-3B0B), through the CPU port while paused
wire hs_vid = hs_address[15:11] == 5'b0010_0;
wire hs_shr = hs_address[15:11] == 5'b0011_1;

logic [10:0] tile_ram_a;
logic  [7:0] vid_cpu_d, col_cpu_d, vid_d, col_d;

assign pr_i[1].a_addr = {5'd0, pause ? hs_address[10:0] : cpu_a[10:0]};
assign pr_i[1].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[1].a_we   = pause ? hs_write & hs_vid : cs_vid & wr;
assign vid_cpu_d = pr_o[1].a_q;
assign pr_i[1].b_addr = {5'd0, tile_ram_a};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d = pr_o[1].b_q;

assign pr_i[2].a_addr = {5'd0, cpu_a[10:0]};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr;
assign col_cpu_d = pr_o[2].a_q;
assign pr_i[2].b_addr = {5'd0, tile_ram_a};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d = pr_o[2].b_q;

logic [9:0] sbuf_a;
logic [7:0] spr_cpu_d, sbuf_d;
assign pr_i[3].a_addr = {6'd0, cpu_a[9:0]};
assign pr_i[3].a_d    = cpu_do;
assign pr_i[3].a_we   = cs_spr & wr;
assign spr_cpu_d = pr_o[3].a_q;
assign pr_i[3].b_addr = {6'd0, sbuf_a};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign sbuf_d = pr_o[3].b_q;

logic [15:0] z_a;
logic  [7:0] z_do;
logic        z_shr_we;
logic  [7:0] shr_cpu_d, shr_z_d;
assign pr_i[4].a_addr = {5'd0, pause ? hs_address[10:0] : cpu_a[10:0]};
assign pr_i[4].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[4].a_we   = pause ? hs_write & hs_shr : cs_shr & wr;
assign shr_cpu_d = pr_o[4].a_q;
assign pr_i[4].b_addr = {5'd0, z_a[10:0]};
assign pr_i[4].b_d    = z_do;
assign pr_i[4].b_we   = z_shr_we;
assign shr_z_d = pr_o[4].b_q;

assign hs_data_out = hs_vid ? vid_cpu_d : shr_cpu_d;

always_comb begin
    if      (cs_rom) bus_d = rom2_d;
    else if (cs_vid) bus_d = vid_cpu_d;
    else if (cs_col) bus_d = col_cpu_d;
    else if (cs_spr) bus_d = spr_cpu_d;
    else if (cs_shr) bus_d = shr_cpu_d;
    else             bus_d = 8'hFF;
end

// main latch: [0] / [1] coin counters, [5] flip screen, [7] IRQ enable
logic [7:0] mainlatch = 8'h00;
logic [7:0] scroll_h = 8'h00, scroll_v = 8'h00;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        mainlatch <= 8'h00;
    end else if (wr) begin
        if (cs_latch) mainlatch[cpu_a[2:0]] <= cpu_do[0];
        if (cs_scry)  scroll_h <= cpu_do;
        if (cs_scrx)  scroll_v <= cpu_do;
    end
end

// vblank IRQ while enabled; cleared by the enable bit or when the CPU takes the IRQ vector
always_ff @(posedge clk) begin
    if (cpu_rst || !mainlatch[7])                    irq_ff <= 1'b0;
    else if (vblank_start)                           irq_ff <= 1'b1;
    else if (fall_e && cpu_rw && cpu_a == 16'hFFF8)  irq_ff <= 1'b0;
end

wire tflip = mainlatch[5];

/////////////////////////////  Z80 sound CPU, AY-3-8910, 8039  /////////////////////////////

logic  [7:0] z_di;
logic        z_m1_n, z_mreq_n, z_iorq_n, z_rd_n, z_wr_n, z_rfsh_n;
logic        z_irq = 1'b0;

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
assign z_rd_n   = z80_1_o.rd_n;
assign z_wr_n   = z80_1_o.wr_n;
assign z_rfsh_n = z80_1_o.rfsh_n;

// vblank IRQ, held until the Z80 acknowledges it
always_ff @(posedge clk) begin
    if (cpu_rst)                   z_irq <= 1'b0;
    else if (vblank_start)         z_irq <= 1'b1;
    else if (~z_m1_n & ~z_iorq_n)  z_irq <= 1'b0;
end

wire z_mem    = ~z_mreq_n & z_rfsh_n;
wire z_cs_rom = z_mem && z_a[15:13] == 3'd0;        // 0000-1FFF
wire z_cs_mir = z_mem && z_a[15:13] == 3'd1;        // 2000 8039 IRQ
wire z_cs_lat = z_mem && z_a[15:13] == 3'd2;        // 4000 sound latch (to the 8039)
wire z_cs_in  = z_mem && z_a[15:13] == 3'd3;        // 6000-6002 inputs
wire z_cs_dsw = z_mem && z_a[15:13] == 3'd4;        // 8000 DSW2, 8001 DSW1
wire z_cs_wd  = z_mem && z_a[15:13] == 3'd6 && z_a[0];   // C001 watchdog
wire z_cs_shr = z_mem && z_a[15:11] == 5'b1110_0;   // E000-E7FF shared RAM
wire z_io     = ~z_iorq_n & z_m1_n;                 // AY: out 00 address, out 02 data, in 00-02 data

assign rom2b_a  = z_a;
assign z_shr_we = z_cs_shr & ~z_wr_n;

logic z_wr_d = 1'b0;
always_ff @(posedge clk) z_wr_d <= z_mem & ~z_wr_n;
wire z_wr_edge = z_mem & ~z_wr_n & ~z_wr_d;

logic main_wr_d = 1'b0;
always_ff @(posedge clk) main_wr_d <= wr & cs_wdog;
assign wd_kick = (wr & cs_wdog & ~main_wr_d) | (z_wr_edge & z_cs_wd);

wire ay_port_ok = z_a[7:2] == 6'd0 && z_a[1:0] != 2'd3;
wire ay_bdir = z_io & ~z_wr_n & ay_port_ok & ~z_a[0];
wire ay_bc1  = z_io & ay_port_ok & ((~z_wr_n & z_a[1:0] == 2'd0) | ~z_rd_n);

logic [12:0] tdiv = 13'd0;                          // AY clock / 512 timer on AY port A
always_ff @(posedge clk) if (ay_ce) tdiv <= tdiv + 13'd1;

logic [7:0] snd_latch = 8'h00;
logic       mcu_irq = 1'b0;
logic [7:0] mcu_p1, mcu_p2;

assign ay_i.rst    = reset;
assign ay_i.ce     = ay_ce;
assign ay_i.sel    = 1'b1;
assign ay_i.bc2    = 1'b1;
assign ay_i.bdir   = ay_bdir;
assign ay_i.bc1    = ay_bc1;
assign ay_i.din    = z_do;
assign ay_i.ioa_in = {tdiv[12:9], 1'b0, mcu_p2[6:4]};
assign ay_i.iob_in = 8'hFF;
assign ay_i.ym = 1'b0;

logic [7:0] in_d;
always_comb begin
    case (z_a[1:0])
        2'd0:    in_d = in0;
        2'd1:    in_d = in1;
        2'd2:    in_d = in2;
        default: in_d = 8'hFF;
    endcase
end

always_comb begin
    if      (z_cs_rom) z_di = rom2b_d;
    else if (z_cs_in)  z_di = in_d;
    else if (z_cs_dsw) z_di = z_a[0] ? dsw0 : dsw1;
    else if (z_cs_shr) z_di = shr_z_d;
    else if (z_io)     z_di = ay_o.dout;
    else               z_di = 8'hFF;
end

// 8039: the sound latch on every external read; P1 = DAC, P2 [6:4] = status to AY port A, P2 [7] low clears its IRQ
always_ff @(posedge clk) begin
    if (cpu_rst) begin
        snd_latch <= 8'h00;
        mcu_irq   <= 1'b0;
    end else begin
        if (z_wr_edge & z_cs_lat) snd_latch <= z_do;
        if (~mcu_p2[7])                    mcu_irq <= 1'b0;
        else if (z_wr_edge & z_cs_mir)     mcu_irq <= 1'b1;
    end
end

assign mcu_rom_a = mcs48_0_o.pmem_a;
assign mcu_p1    = mcs48_0_o.p1;
assign mcu_p2    = mcs48_0_o.p2;

assign mcs48_0_i.reset_n = ~cpu_rst;
assign mcs48_0_i.xtal_en = mcu_ce;
assign mcs48_0_i.int_n   = ~mcu_irq;
assign mcs48_0_i.t0      = 1'b0;
assign mcs48_0_i.t1      = 1'b0;
assign mcs48_0_i.p1_in   = 8'hFF;
assign mcs48_0_i.p2_in   = 8'hFF;
assign mcs48_0_i.db      = snd_latch;
assign mcs48_0_i.pmem_d  = mcu_rom_d;

/////////////////////////////  Tilemap and panel: one fetch per pixel  /////////////////////////////

// Screen (x, y) -> picture (xr, yr) after CRT flip -> tilemap / panel coordinates (xt, yt) after board flip
wire [8:0] sx = hcnt - 9'd224;
wire [7:0] sy = vcnt[7:0];
wire [8:0] xr = crt_flip ? 9'd287 - sx : sx;
wire [7:0] yr = crt_flip ? ~sy : sy;
wire [8:0] xt = tflip ? 9'd287 - xr : xr;
wire [7:0] yt = tflip ? ~yr : yr;
wire       panel = xt < 9'd48;
wire [7:0] tu = xt[7:0] + scroll_h - 8'd32;
wire [7:0] tv = yt + scroll_v;
wire [2:0] t_px = panel ? xt[2:0] : tu[2:0];
wire [2:0] t_py = panel ? yt[2:0] : tv[2:0];

assign tile_ram_a = panel ? {1'b1, yt[7:3], xt[7:3]} : {1'b0, tv[7:3], tu[7:3]};

logic [13:0] tile_rom_a;
logic  [3:0] t_col;
logic        t_lo;
logic  [7:0] clut_a;
logic        t_panel;
assign rom1_a      = tile_rom_a;
assign prom_clut_a = clut_a;

wire [2:0] t_fx = t_px ^ {3{col_d[6]}};
wire [2:0] t_fy = t_py ^ {3{col_d[5]}};

// Sprite line buffer read for this pixel: index = picture x - 32 (x + 11 when the board is flipped)
wire [7:0] lb_rd_a  = tflip ? xr[7:0] + 8'd11 : xr[7:0] - 8'd32;
wire       lb_show  = tflip ? xr <= 9'd244 : xr >= 9'd32;
wire       lb_clr   = tflip ? xr <= 9'd255 : xr >= 9'd32;
logic      rd_sel;
logic [7:0] lb_q0, lb_q1;
wire  [7:0] lb_q = rd_sel ? lb_q1 : lb_q0;
logic [3:0] spr_pix;
logic       spr_on;
logic [4:0] pal_a;

always_ff @(posedge clk) begin
    case (ph)
        3'd1: begin                                 // tile / colour RAM data -> tile ROM address
            tile_rom_a <= {col_d[7], vid_d, t_fy, t_fx[2:1]};
            t_lo       <= t_fx[0];
            t_col      <= col_d[3:0];
            t_panel    <= panel;
            spr_pix    <= lb_q[3:0];
            spr_on     <= lb_show && !raw_hblank;
        end
        3'd3: clut_a <= {t_col, t_lo ? rom1_d[3:0] : rom1_d[7:4]};
        3'd5: pal_a  <= (!t_panel && spr_on && spr_pix != 4'd0) ? {1'b0, spr_pix} : {1'b1, prom_clut_q[3:0]};
        default: ;
    endcase
end

assign prom_pal_a = pal_a;

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite RAM: 256 x {attr, y, code, x}; attr [7] flip y, [6] low = flip x, [3:0] colour. Sprite 255 is drawn first,
// sprite 0 last (on top). y on screen = 255 - (y + 16) (+ 2 flipped); x on screen = x + 32 (x - 11 flipped).
logic       sp_buf;
logic [7:0] lb_wr_a, lb_wr_d;
logic       lb_wr = 1'b0;
wire        clr_now = ph == 3'd2 && !raw_hblank && lb_clr;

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

typedef enum logic [3:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_A3, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [7:0] sp_slot;
logic [7:0] sp_line;
logic [7:0] sp_attr;
logic [7:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

wire [8:0] sp_y  = {1'b0, 8'd239 - sbuf_d} + (tflip ? 9'd2 : 9'd0);
wire [9:0] sp_dy = {2'b00, sp_line} - {1'b0, sp_y};
wire [3:0] sp_p   = sp_k[4:1];
wire [3:0] sp_col = sp_attr[6] ? sp_p : ~sp_p;

logic        s_v[2], s_h[2];
logic  [1:0] s_n[2];
logic  [3:0] s_c[2];
logic  [8:0] s_i[2];
logic        q_v[2];
logic  [8:0] q_i[2];
logic  [7:0] lo_byte;
logic [14:0] spr_rom_a;
logic  [7:0] spr_slut_a;

assign rom0_a      = spr_rom_a;
assign prom_slut_a = spr_slut_a;

wire [1:0] hn = s_n[1];
wire [3:0] s_pen = {rom0_d[3 - hn], rom0_d[7 - hn], lo_byte[3 - hn], lo_byte[7 - hn]};

always_ff @(posedge clk) begin
    s_v[0]    <= sp_st == SP_PIX;
    s_h[0]    <= sp_k[0];
    s_n[0]    <= sp_col[1:0];
    s_c[0]    <= sp_attr[3:0];
    s_i[0]    <= {1'b0, sp_x} + {5'd0, sp_p};
    spr_rom_a <= {sp_k[0], sp_code, sp_row[3], sp_col[3:2], sp_row[2:0]};
    s_v[1] <= s_v[0]; s_h[1] <= s_h[0]; s_n[1] <= s_n[0]; s_c[1] <= s_c[0]; s_i[1] <= s_i[0];

    if (s_v[1] && !s_h[1]) lo_byte <= rom0_d;
    spr_slut_a <= {s_c[1], s_pen};
    q_v[0] <= s_v[1] && s_h[1];
    q_i[0] <= s_i[1];
    q_v[1] <= q_v[0];
    q_i[1] <= q_i[0];

    lb_wr   <= q_v[1] && !q_i[1][8] && prom_slut_q[3:0] != 4'd0;
    lb_wr_a <= q_i[1][7:0];
    lb_wr_d <= {4'd0, prom_slut_q[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin sbuf_a <= {sp_slot, 2'd1}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_dy[9:4] == 6'd0) begin
                sp_row <= sp_dy[3:0];
                sbuf_a <= {sp_slot, 2'd0};
                sp_st  <= SP_A0;
            end else if (sp_slot == 8'd0)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 8'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin sbuf_a <= {sp_slot, 2'd2}; sp_st <= SP_A1; end
        SP_A1: begin sp_attr <= sbuf_d; sbuf_a <= {sp_slot, 2'd3}; sp_st <= SP_A2; end
        SP_A2: begin sp_code <= sbuf_d; sp_st <= SP_A3; end
        SP_A3: begin
            sp_x <= sbuf_d;
            if (sp_attr[7]) sp_row <= ~sp_row;
            sp_k  <= 5'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 5'd1;
            if (sp_k == 5'd31) begin
                if (sp_slot == 8'd0)
                    sp_st <= SP_IDLE;
                else begin
                    sp_slot <= sp_slot - 8'd1;
                    sp_st   <= SP_Y0;
                end
            end
        end
        default: sp_st <= SP_IDLE;
    endcase

    if (line_start) begin
        sp_line <= crt_flip ? ~(vcnt[7:0] + 8'd1) : vcnt[7:0] + 8'd1;
        sp_buf  <= ~vcnt[0];
        sp_slot <= 8'd255;
        sp_st   <= SP_Y0;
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

// AY channels through switchable RC low-passes (port B: 2 bits per channel, 0.01 / 0.22 uF), mixed with the
// 8039's 8-bit DAC, then a ~15 kHz low-pass and a slow DC tracker.
function automatic [15:0] flt_k(input [1:0] s);
    case (s)
        2'd1:    flt_k = 16'd27489;
        2'd2:    flt_k = 16'd1600;
        2'd3:    flt_k = 16'd1531;
        default: flt_k = 16'd0;
    endcase
endfunction

logic [2:0] fdiv = 3'd0;
logic       f_ce = 1'b0;
always_ff @(posedge clk) begin
    f_ce <= 1'b0;
    if (ay_ce_raw) begin
        fdiv <= fdiv + 3'd1;
        f_ce <= (fdiv == 3'd7);
    end
end

wire [7:0] ay_pb = ay_o.iob_out;

// Channel level for the filter stage: the chip's legacy-curve value (-4096..12288, 32768 = 1.0) with its idle level removed,
// 0..255 (volume 15 = 256, clamped).
function automatic [7:0] ay_lvl(input signed [15:0] cv);
    logic [15:0] u;
    begin
        u = cv + 16'sd4096;
        ay_lvl = u[14] ? 8'd255 : u[13:6];
    end
endfunction

logic [23:0] ch_mem[3];
logic  [1:0] fch = 2'd3;
logic  [7:0] f_in;
logic  [1:0] f_sel;

always_comb begin
    case (fch)
        2'd0:    begin f_in = ay_lvl(ay_o.ch_val[15:0]); f_sel = ay_pb[1:0]; end
        2'd1:    begin f_in = ay_lvl(ay_o.ch_val[31:16]); f_sel = ay_pb[3:2]; end
        default: begin f_in = ay_lvl(ay_o.ch_val[47:32]); f_sel = ay_pb[5:4]; end
    endcase
end

wire        [23:0] f_mem  = ch_mem[(fch > 2'd2) ? 2'd2 : fch];
wire signed [24:0] f_diff = $signed({1'b0, f_in, 16'd0}) - $signed({1'b0, f_mem});
wire signed [41:0] f_prod = f_diff * $signed({1'b0, flt_k(f_sel)});
wire        [23:0] f_next = f_mem + f_prod[39:16];

always_ff @(posedge clk) begin
    if (f_ce) fch <= 2'd0;
    else if (fch != 2'd3) begin
        ch_mem[fch] <= (f_sel == 2'd0) ? {f_in, 16'd0} : f_next;
        fch <= fch + 2'd1;
    end
end

localparam [12:0] AY_K = 13'd2;     // AY channel level weight (0.30 route level)
logic [12:0] mix;
always_ff @(posedge clk)
    mix <= AY_K * ({5'd0, ch_mem[0][23:16]} + {5'd0, ch_mem[1][23:16]} + {5'd0, ch_mem[2][23:16]}) +
           13'd6 * {5'd0, mcu_p1};

logic [28:0] lp1 = 29'd0, lp2 = 29'd0;
wire  signed [29:0] lp1_d = $signed({1'b0, mix, 16'd0}) - $signed({1'b0, lp1});
wire  signed [29:0] lp2_d = $signed({1'b0, lp1}) - $signed({1'b0, lp2});
wire  signed [46:0] lp1_p = lp1_d * $signed(17'sd22564);
wire  signed [46:0] lp2_p = lp2_d * $signed(17'sd22564);
always_ff @(posedge clk) if (f_ce) begin
    lp1 <= lp1 + lp1_p[44:16];
    lp2 <= lp2 + lp2_p[44:16];
end

logic [28:0] dc_avg = 29'd0;
wire  signed [29:0] dc_diff = $signed({1'b0, lp2}) - $signed({1'b0, dc_avg});
wire  signed [29:0] dc_step = dc_diff >>> 12;
always_ff @(posedge clk) if (f_ce) dc_avg <= dc_avg + dc_step[28:0];

wire signed [22:0] ac   = $signed({2'b00, lp2[28:8]}) - $signed({2'b00, dc_avg[28:8]});
wire signed [32:0] ac_g = ac * $signed(11'sd683);
wire signed [18:0] ac_s = ac_g[32:14];
assign audio = ac_s > 19'sd32767 ? 16'sd32767 : ac_s < -19'sd32768 ? -16'sd32768 : ac_s[15:0];

assign pr_i[0] = '0;
assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
