//  Based on MAME finalizr.cpp, konami1.cpp (Nicola Salmoria, Olivier Galibert, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Finalizer board (GX523): KONAMI-1 main CPU at 1.536 MHz (program 4000-FFFF), SN76489A (1.536 MHz) written
// directly by it, M58715 sound CPU (an 8049: 2K program, 128 bytes RAM) at 6.144 MHz with an 8-bit R-2R DAC on P1.
// The main CPU raises the sound CPU's INT with a write to 081C and passes a byte through the 081D latch (read by the
// sound CPU's external reads); the sound CPU clears its INT by taking P2 bit 7 low.
// 288 x 224 raster (6.144 MHz pixel, 384 x 264): a 256 x 256 background tilemap with one X scroll, sprites over it,
// and a fixed 40-pixel strip of a second tilemap (score panel) over both at the left edge.
// Graphics: one 96K 4bpp packed region, read as two byte planes in parallel (even bytes / odd bytes, one 16-bit word
// = 4 pixels), once for the tiles and once for the sprites. 102 five-byte sprites in two RAM banks, sizes 8x8 to
// 32x32. Tiles are fetched per pixel (8-clock slots); the sprites of the next line go into a line buffer during the
// current line. Board flip (0004 bit 3) turns the whole picture by 180 degrees, as CRT flip does.
// The main CPU program is read through the DDR3 byte port: the CPU clock enables wait while the byte is not there.
//
// RAM pool:
//   block 0  RAM 3000-3FFF (sprite RAM 0 at 000, sprite RAM 1 at 800)   A: main CPU / hiscore   B: sprite engine
//   block 1  colour RAM 2000-23FF (000), 2800-2BFF (400)               A: main CPU             B: tile fetch
//   block 2  video RAM 2400-27FF (000), 2C00-2FFF (400)                A: main CPU             B: tile fetch
//   block 5 / 6  sprite line buffers (index = picture x - 32)          A: sprite engine        B: display read + clear
//   blocks 3, 4, 7, 8 unused

module finalizr_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [7:0] in0,            // SYSTEM (bit 7 = VBLANK, from the board)
    input  logic  [7:0] in1,            // P1
    input  logic  [7:0] in2,            // P2
    input  logic  [7:0] dsw0,           // DSW1 (coinage)
    input  logic  [7:0] dsw1,           // DSW2
    input  logic  [7:0] dsw2,           // DSW3

    output logic [15:0] rom2_a,     // gfx1 even bytes (high plane, 48K), tile fetch
    input  logic  [7:0] rom2_d,
    output logic [15:0] rom6_a,     // gfx1 odd bytes (low plane, 48K), tile fetch
    input  logic  [7:0] rom6_d,
    output logic [15:0] rom2b_a,    // gfx1 even bytes, sprite fetch
    input  logic  [7:0] rom2b_d,
    output logic [15:0] rom4_a,     // gfx1 odd bytes, sprite fetch
    input  logic  [7:0] rom4_d,
    output logic [11:0] mcu_rom_a,  // 8039-family sound CPU program (2K)
    input  logic  [7:0] mcu_rom_d,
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
    output chip_pool_pkg::mcs48_i_t    mcs48_i,
    input  chip_pool_pkg::mcs48_o_t    mcs48_o,
    output chip_pool_pkg::sn76489_i_t  sn76489_i,
    input  chip_pool_pkg::sn76489_o_t  sn76489_o,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic  [7:0] prom_rg_a,      // t8 R block: palette PROM 1 (32 x 8, R / G nibbles)
    input  logic  [7:0] prom_rg_q,
    output logic  [7:0] prom_bl_a,      // t8 G block: palette PROM 2 (32 x 8, B nibble)
    input  logic  [7:0] prom_bl_q,
    output logic  [7:0] prom_clut_a,    // t8 char LUT block
    input  logic  [7:0] prom_clut_q,
    output logic  [7:0] prom_slut_a,    // t8 sprite LUT block
    input  logic  [7:0] prom_slut_q,

    output logic signed [15:0] audio
);

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

wire [2:0] ph = div[2:0];                           // pixel slot phase; the pixel counter moves at phase 7
assign ce_pix = (ph == 3'd7);                       // 6.144 MHz
wire   sn_ce  = (div == 5'd31) & ~pause;            // SN76489A, 18.432 MHz / 12
wire   mcu_ce = (ph == 3'd3) & ~pause;              // M58715 XTAL, 18.432 MHz / 3

logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);

// 384 x 264 at 6.144 MHz: hcnt 224-511 = screen x 0-287, vcnt 256-511 = screen line 0-255 (visible 16-239),
// vcnt 248-255 = lines 256-263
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

wire line_start = ce_pix && hcnt == 9'd128;
wire x0         = ce_pix && hcnt == 9'd223;         // the next pixel is x 0 of line vcnt
wire irq_line   = x0 && vcnt == 9'd496;             // line 240
wire nmi_line   = x0 && ((vcnt[8] && vcnt[4:0] == 5'd0) || vcnt == 9'd248);   // lines 0, 32 .. 224, 256

// SYSTEM bit 7: low from line 240 to line 15
logic vbl = 1'b1;
always_ff @(posedge clk) if (x0) vbl <= raw_vblank;

// Watchdog: off until the first kick (0818), then about 3 s (182 frames) without a kick resets the main CPU and the
// board registers for one frame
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
logic        irq_ff = 1'b0, nmi_ff = 1'b0, nmi_q = 1'b0;

assign cpu_a   = m6809_0_o.a;
assign cpu_do  = m6809_0_o.dout;
assign cpu_rw  = m6809_0_o.rw;
assign cpu_lic = m6809_0_o.lic;

// Program ROM through the DDR3 byte port. drom_a follows the CPU only on program reads, so RAM / I/O cycles keep
// the cached word. Byte FFFF (also the address of every /VMA cycle) is kept in the board after its first read, so
// those cycles never move the port. The D input is registered once in the pool, so the CPU takes the byte one clock
// after drom_rdy: E / Q wait at the end of a program read until drom_rdy was high on the clock before.
wire a_ffff   = cpu_a == 16'hFFFF;
wire rom_rd   = cpu_rw && cpu_a[15:14] != 2'b00;
logic [7:0] b_ffff = 8'h00;
logic       ffff_v = 1'b0;
wire rom_need = rom_rd && !(a_ffff && ffff_v);

logic rdy_q = 1'b0;
always_ff @(posedge clk) begin
    rdy_q <= drom_rdy;
    if (reset)         drom_a <= 16'hFFFE;
    else if (rom_need) drom_a <= cpu_a;
    if (reset)
        ffff_v <= 1'b0;
    else if (rom_rd && a_ffff && drom_a == 16'hFFFF && drom_rdy) begin
        b_ffff <= drom_q;
        ffff_v <= 1'b1;
    end
end
assign drom_en = ~reset;

// E / Q phase counter: fall_q at 23, fall_e at 31 (1.536 MHz), held at 31 while the program byte is not ready.
// The address is stable from the clock after fall_e, so drom_a has followed it long before phase 31. E / Q keep
// running while the CPU is held in reset (it takes its reset on E).
logic [4:0] cdiv = 5'd0;
wire stall  = cdiv == 5'd31 && rom_need && !rdy_q && !cpu_rst;
wire cpu_go = ~pause_x & ~stall;
always_ff @(posedge clk) if (cpu_go) cdiv <= cdiv + 5'd1;
wire fall_q = cpu_go && cdiv == 5'd23;
wire fall_e = cpu_go && cdiv == 5'd31;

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
assign m6809_0_i.nmi_n   = ~nmi_ff;
assign m6809_0_i.d       = cpu_di;

// opcode fetches (the cycle after LIC, and the byte after a 10 / 11 prefix) are decrypted; vectors are not
logic lic_q = 1'b0, pfx_q = 1'b0;
wire  op_fetch = (lic_q && cpu_a[15:4] != 12'hFFF) || pfx_q;

function automatic [7:0] k1_key(input [1:0] a);           // {A3, A1}
    case (a)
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

wire cs_ctl = cpu_a[15:3] == 13'd0;                 // 0000-0004 video / interrupt registers (005885)
wire cs_io  = cpu_a[15:5] == 11'h040;               // 0800-081F inputs, watchdog, sound
wire cs_col = cpu_a[15:12] == 4'h2 && !cpu_a[10];   // 2000-23FF, 2800-2BFF colour RAM
wire cs_vid = cpu_a[15:12] == 4'h2 &&  cpu_a[10];   // 2400-27FF, 2C00-2FFF video RAM
wire cs_ram = cpu_a[15:12] == 4'h3;                 // 3000-3FFF sprite RAM 0 / 1, work RAM
wire cs_rom = cpu_a[15:14] != 2'b00;                // 4000-FFFF

wire wr = fall_e & ~cpu_rw;

// hiscore: work RAM (3BC0-3C0B), through the CPU port while paused
wire hs_cs = hs_address[15:12] == 4'h3;

logic [11:0] obj_a;
logic  [7:0] ram_cpu_d, obj_d;
assign pr_i[0].a_addr = {4'd0, pause ? hs_address[11:0] : cpu_a[11:0]};
assign pr_i[0].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[0].a_we   = pause ? hs_write & hs_cs : cs_ram & wr;
assign ram_cpu_d = pr_o[0].a_q;
assign pr_i[0].b_addr = {4'd0, obj_a};
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;
assign obj_d = pr_o[0].b_q;

assign hs_data_out = ram_cpu_d;

logic [10:0] tile_ram_a;
logic  [7:0] col_cpu_d, vid_cpu_d, col_d, vid_d;
wire  [10:0] tram_cpu_a = {cpu_a[11], cpu_a[9:0]};

assign pr_i[1].a_addr = {5'd0, tram_cpu_a};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_col & wr;
assign col_cpu_d = pr_o[1].a_q;
assign pr_i[1].b_addr = {5'd0, tile_ram_a};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign col_d = pr_o[1].b_q;

assign pr_i[2].a_addr = {5'd0, tram_cpu_a};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_vid & wr;
assign vid_cpu_d = pr_o[2].a_q;
assign pr_i[2].b_addr = {5'd0, tile_ram_a};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign vid_d = pr_o[2].b_q;

// 0800 DSW3, 0808 DSW2, 0810 SYSTEM, 0811 P1, 0812 P2, 0813 DSW1
logic [7:0] io_d;
always_comb begin
    case (cpu_a[4:3])
        2'd0: io_d = dsw2;
        2'd1: io_d = dsw1;
        2'd2: case (cpu_a[1:0])
                  2'd0: io_d = {~vbl, in0[6:0]};
                  2'd1: io_d = in1;
                  2'd2: io_d = in2;
                  2'd3: io_d = dsw0;
              endcase
        default: io_d = 8'h00;
    endcase
end

always_comb begin
    if      (cs_rom) bus_d = (a_ffff && ffff_v) ? b_ffff : drom_q;
    else if (cs_ram) bus_d = ram_cpu_d;
    else if (cs_col) bus_d = col_cpu_d;
    else if (cs_vid) bus_d = vid_cpu_d;
    else if (cs_io)  bus_d = io_d;
    else             bus_d = 8'h00;
end

// 0001 scroll X; 0003 [1:0] tile bank, [3] sprite RAM bank; 0004 [0] NMI enable, [1] IRQ enable, [3] flip screen.
// 0818 watchdog, 081A SN76489A data, 081C sound CPU INT, 081D sound latch
logic [7:0] scroll = 8'h00;
logic [1:0] charbank = 2'd0;
logic       sprbank = 1'b0, nmi_en = 1'b0, irq_en = 1'b0, bflip = 1'b0;
logic [7:0] snd_latch = 8'h00;
logic       snd_irq = 1'b0, sn_wr = 1'b0;
wire        io_w = wr & cs_io & (cpu_a[4:3] == 2'd3);

assign wd_kick = io_w && cpu_a[2:0] == 3'd0;

always_ff @(posedge clk) begin
    sn_wr <= io_w && cpu_a[2:0] == 3'd2;
    if (cpu_rst) begin
        scroll   <= 8'h00;
        charbank <= 2'd0;
        sprbank  <= 1'b0;
        nmi_en   <= 1'b0;
        irq_en   <= 1'b0;
        bflip    <= 1'b0;
    end else if (wr && cs_ctl) begin
        if (cpu_a[2:0] == 3'd1) scroll <= cpu_do;
        if (cpu_a[2:0] == 3'd3) {sprbank, charbank} <= {cpu_do[3], cpu_do[1:0]};
        if (cpu_a[2:0] == 3'd4) {bflip, irq_en, nmi_en} <= {cpu_do[3], cpu_do[1:0]};
    end
end

// IRQ at line 240, held until the CPU takes its vector; NMI pulses at lines 0, 32 .. 256 (held until sampled)
always_ff @(posedge clk) begin
    if (cpu_rst)                                     irq_ff <= 1'b0;
    else if (irq_line && irq_en)                     irq_ff <= 1'b1;
    else if (fall_e && cpu_rw && cpu_a == 16'hFFF8)  irq_ff <= 1'b0;

    if (cpu_rst) begin
        nmi_ff <= 1'b0;
        nmi_q  <= 1'b0;
    end else if (nmi_line && nmi_en) begin
        nmi_ff <= 1'b1;
        nmi_q  <= 1'b0;
    end else begin
        if (fall_q && nmi_ff) nmi_q <= 1'b1;
        if (fall_e && nmi_q) begin
            nmi_ff <= 1'b0;
            nmi_q  <= 1'b0;
        end
    end
end

// 081A: the written byte goes straight to the SN76489A (one write strobe per CPU write)
logic [7:0] sn_d = 8'h00;
always_ff @(posedge clk) if (io_w && cpu_a[2:0] == 3'd2) sn_d <= cpu_do;

assign sn76489_i.rst  = reset;
assign sn76489_i.ce   = sn_ce;
assign sn76489_i.wr_n = ~sn_wr;
assign sn76489_i.cs_n = ~sn_wr;
assign sn76489_i.din  = sn_d;

/////////////////////////////  M58715 sound CPU  /////////////////////////////

// External reads return the sound latch; P1 = DAC; P2 bit 7 low clears INT (the 081C write sets it)
logic [7:0] mcu_p1, mcu_p2;
assign mcu_p1    = mcs48_o.p1;
assign mcu_p2    = mcs48_o.p2;
assign mcu_rom_a = mcs48_o.pmem_a;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        snd_latch <= 8'h00;
        snd_irq   <= 1'b0;
    end else begin
        if (io_w && cpu_a[2:0] == 3'd5)          snd_latch <= cpu_do;
        if (~mcu_p2[7])                           snd_irq   <= 1'b0;
        else if (io_w && cpu_a[2:0] == 3'd4)     snd_irq   <= 1'b1;
    end
end

assign mcs48_i.reset_n = ~cpu_rst;
assign mcs48_i.xtal_en = mcu_ce;
assign mcs48_i.int_n   = ~snd_irq;
assign mcs48_i.t0      = 1'b0;
assign mcs48_i.t1      = 1'b0;
assign mcs48_i.p1_in   = 8'hFF;
assign mcs48_i.p2_in   = 8'hFF;
assign mcs48_i.db      = snd_latch;
assign mcs48_i.pmem_d  = mcu_rom_d;

/////////////////////////////  Tilemaps: one fetch per pixel  /////////////////////////////

// Screen (x, y) -> picture (px, py) after the board / CRT flips. Picture x 0-39 shows the panel tilemap (no scroll),
// the rest the background tilemap at x + scroll - 40.
wire       tflip = bflip ^ crt_flip;
wire [8:0] sx  = hcnt - 9'd224;
wire [8:0] px  = tflip ? 9'd287 - sx : sx;
wire [7:0] py  = vcnt[7:0] ^ {8{tflip}};
wire       pnl = px < 9'd40;
wire [7:0] tx  = pnl ? px[7:0] : px[7:0] + scroll - 8'd40;

assign tile_ram_a = {pnl, py[7:3], tx[7:3]};

// Tile: colour RAM [7:6] code bits 9-8, [5] flip y, [4] flip x, [3:0] colour; background code bits 11-10 = bank.
// A row of 8 pixels is two words (both planes at once): word = {code, row, x[2]}, plane x[1], nibble x[0].
logic [15:0] tile_rom_a;
logic  [1:0] t_sel;
logic  [3:0] t_col;
logic  [7:0] clut_a;
logic        t_pnl;
assign rom2_a      = tile_rom_a;
assign rom6_a      = tile_rom_a;
assign prom_clut_a = clut_a;

wire [2:0] t_fx = tx[2:0] ^ {3{col_d[4]}};
wire [2:0] t_fy = py[2:0] ^ {3{col_d[5]}};
wire [7:0] t_by = t_sel[1] ? rom6_d : rom2_d;

// Sprite line buffer read for this pixel: index = picture x - 32; shown from x 40, cleared from x 32
wire [7:0] lb_rd_a = px[7:0] - 8'd32;
wire       lb_clr  = px >= 9'd32;
logic      rd_sel;
logic [7:0] lb_q0, lb_q1;
wire  [7:0] lb_q = rd_sel ? lb_q1 : lb_q0;
logic [4:0] spr_pix;
logic [4:0] pal_a;

always_ff @(posedge clk) begin
    case (ph)
        3'd1: begin                                 // tile / colour RAM data -> tile ROM address
            tile_rom_a <= {pnl ? 2'b00 : charbank, col_d[7:6], vid_d, t_fy, t_fx[2]};
            t_sel      <= t_fx[1:0];
            t_col      <= col_d[3:0];
            t_pnl      <= pnl;
            spr_pix    <= lb_q[4:0];
        end
        3'd3: clut_a <= {t_col, t_sel[0] ? t_by[3:0] : t_by[7:4]};
        3'd5: pal_a  <= (!t_pnl && spr_pix[4]) ? {1'b0, spr_pix[3:0]} : {1'b1, prom_clut_q[3:0]};
        default: ;
    endcase
end

assign prom_rg_a = {3'd0, pal_a};
assign prom_bl_a = {3'd0, pal_a};

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// 5 bytes per sprite: [0] code bits 7-0, [1] [7:4] colour, [3:0] code bits 11-8, [2] y, [3] x, [4] [6] flip y,
// [5] flip x, [4:2] size (1xx 32x32, 000 16x16, 001 16x8, 010 8x16, 011 8x8), [0] x bit 8 (subtracted).
// Picture x = x + 41 (- 256 when [4].0 is set), top line = y. Sprite 0 is drawn first, sprite 101 last (on top);
// pen 0 is clear.
// A 32x32 sprite is the 16x16 tiles code + 0..3; the 8-pixel sizes use a quarter of 16x16 tile code[9:0]
// (code bit 10 = right half, bit 11 = bottom half where the size is 8 wide / 8 high).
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

typedef enum logic [3:0] { SP_IDLE, SP_A, SP_B, SP_C, SP_D, SP_E, SP_F, SP_G, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [8:0] sp_base;                                // byte offset of the sprite (5 x index)
logic       sp_bank;
logic [7:0] sp_line;
logic [7:0] sp_y;
logic [5:0] sp_b4;                                  // [5] flip x, [4:2] size, [0] x bit 8
logic [11:0] sp_code;
logic [3:0] sp_col;
logic [9:0] sp_s;                                   // line buffer index of the sprite's first pixel
logic [4:0] sp_lx, sp_iy, sp_wm;

wire [8:0] sp_dy  = {1'b0, sp_line} - {1'b0, sp_y};
wire       sp_hit = sp_dy[8:5] == 4'd0 && (obj_d[4] || (!sp_dy[4] && (!obj_d[2] || !sp_dy[3])));
wire [4:0] sp_hm  = obj_d[4] ? 5'd31 : obj_d[2] ? 5'd7 : 5'd15;
wire [4:0] sp_ix  = sp_lx ^ (sp_wm & {5{sp_b4[5]}});
wire [9:0] sp_c16 = sp_code[9:0] + {8'd0, sp_b4[4] & sp_iy[4], sp_b4[4] & sp_ix[4]};
wire       sp_qy  = (sp_b4[4] | ~sp_b4[2]) ? sp_iy[3] : sp_code[11];
wire       sp_qx  = (sp_b4[4] | ~sp_b4[3]) ? sp_ix[3] : sp_code[10];

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_A: begin obj_a <= {sp_bank, 2'b00, sp_base + 9'd2}; sp_st <= SP_B; end        // y
        SP_B: begin obj_a <= {sp_bank, 2'b00, sp_base + 9'd4}; sp_st <= SP_C; end        // size / flips
        SP_C: begin
            sp_y  <= obj_d;
            obj_a <= {sp_bank, 2'b00, sp_base};                                         // code
            sp_st <= SP_D;
        end
        SP_D: begin
            sp_b4 <= obj_d[5:0];
            sp_wm <= obj_d[4] ? 5'd31 : obj_d[3] ? 5'd7 : 5'd15;
            sp_iy <= sp_dy[4:0] ^ (sp_hm & {5{obj_d[6]}});
            obj_a <= {sp_bank, 2'b00, sp_base + 9'd1};                                  // code high, colour
            if (sp_hit)
                sp_st <= SP_E;
            else if (sp_base == 9'd505)
                sp_st <= SP_IDLE;
            else begin
                sp_base <= sp_base + 9'd5;
                sp_st   <= SP_A;
            end
        end
        SP_E: begin
            sp_code[7:0] <= obj_d;
            obj_a <= {sp_bank, 2'b00, sp_base + 9'd3};                                  // x
            sp_st <= SP_F;
        end
        SP_F: begin
            sp_code[11:8] <= obj_d[3:0];
            sp_col        <= obj_d[7:4];
            sp_st         <= SP_G;
        end
        SP_G: begin
            sp_s  <= {2'b00, obj_d} + 10'd9 - {1'b0, sp_b4[0], 8'd0};
            sp_lx <= 5'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_lx <= sp_lx + 5'd1;
            if (sp_lx == sp_wm) begin
                if (sp_base == 9'd505)
                    sp_st <= SP_IDLE;
                else begin
                    sp_base <= sp_base + 9'd5;
                    sp_st   <= SP_A;
                end
            end
        end
        default: sp_st <= SP_IDLE;
    endcase

    if (line_start) begin
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{tflip}};
        sp_buf  <= ~vcnt[0];
        sp_bank <= sprbank;
        sp_base <= 9'd0;
        sp_st   <= SP_A;
    end
end

// Pixel pipe: word address -> (2 clocks) ROM bytes -> pen -> sprite LUT -> (1 clock) line buffer write
logic [15:0] spr_rom_a;
logic  [7:0] spr_slut_a;
logic        p_v[4];
logic  [1:0] p_sel[2];
logic  [3:0] p_col[2];
logic  [9:0] p_idx[4];

assign rom2b_a     = spr_rom_a;
assign rom4_a      = spr_rom_a;
assign prom_slut_a = spr_slut_a;

wire [7:0] p_by  = p_sel[1][1] ? rom4_d : rom2b_d;
wire [3:0] p_pen = p_sel[1][0] ? p_by[3:0] : p_by[7:4];

always_ff @(posedge clk) begin
    spr_rom_a <= {sp_c16, sp_qy, sp_qx, sp_iy[2:0], sp_ix[2]};
    p_v[0]    <= sp_st == SP_PIX;
    p_sel[0]  <= sp_ix[1:0];
    p_col[0]  <= sp_col;
    p_idx[0]  <= sp_s + {5'd0, sp_lx};
    p_v[1] <= p_v[0]; p_sel[1] <= p_sel[0]; p_col[1] <= p_col[0]; p_idx[1] <= p_idx[0];

    spr_slut_a <= {p_col[1], p_pen};
    p_v[2]   <= p_v[1] && p_pen != 4'd0 && p_idx[1][9:8] == 2'b00;
    p_idx[2] <= p_idx[1];
    p_v[3]   <= p_v[2];
    p_idx[3] <= p_idx[2];

    lb_wr   <= p_v[3];
    lb_wr_a <= p_idx[3][7:0];
    lb_wr_d <= {4'b0001, prom_slut_q[3:0]};
end

/////////////////////////////  Palette and output  /////////////////////////////

// Palette PROM 1: [3:0] red, green from [4] / [6] / [5] / [7] (lowest weight first); PROM 2 [3:0] blue.
// 2.2k / 1k / 470 / 220 ohm against a 470 ohm pull-down, full scale 255.
function automatic [7:0] dac4(input [3:0] b);
    case (b)
        4'd0:  dac4 = 8'd0;   4'd1:  dac4 = 8'd14;  4'd2:  dac4 = 8'd31;  4'd3:  dac4 = 8'd46;
        4'd4:  dac4 = 8'd67;  4'd5:  dac4 = 8'd81;  4'd6:  dac4 = 8'd98;  4'd7:  dac4 = 8'd112;
        4'd8:  dac4 = 8'd143; 4'd9:  dac4 = 8'd157; 4'd10: dac4 = 8'd174; 4'd11: dac4 = 8'd188;
        4'd12: dac4 = 8'd209; 4'd13: dac4 = 8'd224; 4'd14: dac4 = 8'd241; 4'd15: dac4 = 8'd255;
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
            video_r <= dac4(prom_rg_q[3:0]);
            video_g <= dac4({prom_rg_q[7], prom_rg_q[5], prom_rg_q[6], prom_rg_q[4]});
            video_b <= dac4(prom_bl_q[3:0]);
        end
    end
end

/////////////////////////////  Audio  /////////////////////////////

// SN76489A (0.75) and the 8-bit R-2R DAC (0.325) summed at their relative levels (one SN channel at full volume
// = 12 x +-255, DAC step = 83); a slow DC tracker centres the sum
logic [7:0] fdiv = 8'd0;
always_ff @(posedge clk) fdiv <= fdiv + 8'd1;

wire signed [10:0] sn_snd = sn76489_o.sound;
wire signed [17:0] sn_x   = (18'(sn_snd) <<< 3) + (18'(sn_snd) <<< 2);
wire        [14:0] dac_x  = {mcu_p1, 6'd0} + {2'd0, mcu_p1, 4'd0} + {6'd0, mcu_p1, 1'b0} + {7'd0, mcu_p1};
wire signed [18:0] mix    = 19'(sn_x) + $signed({4'd0, dac_x});
wire signed [34:0] mix_f  = 35'(mix) <<< 16;        // tracker keeps 16 fractional bits, so it settles to zero
logic signed [34:0] dc = 35'sd0;
always_ff @(posedge clk) if (fdiv == 8'd0) dc <= dc + ((mix_f - dc) >>> 12);

wire signed [19:0] ac = 20'(mix) - 20'((dc + 35'sd32768) >>> 16);   // rounded: the settled residue gives exactly 0
assign audio = ac > 20'sd32767 ? 16'sd32767 : ac < -20'sd32768 ? -16'sd32768 : ac[15:0];

assign pr_i[3] = '0;
assign pr_i[4] = '0;
assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
