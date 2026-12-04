//  Based on MAME jailbrek.cpp, k005849.cpp, konami1.cpp (Ernesto Corvi, hap, Olivier Galibert, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Jail Break / Manhattan 24 Bunsyo board (GX507): KONAMI-1 (encrypted 6809) at 1.536 MHz writing one SN76489A
// (1.536 MHz) and a VLM5030 (own 3.579545 MHz crystal) directly, no sound CPU. Konami 005849: 64x32 tilemap of 1024
// 8x8 4bpp tiles (no flip, no priority) scrolled per 8-line row in X or per 16-pixel column in Y (ctrl 2 bit 2),
// 48 16x16 4bpp sprites from one of two 256-byte sprite RAM banks (ctrl 3 bit 3), IRQ at line 240 and NMI at lines
// 16, 48 .. 240 (ctrl 4 enables), flip (ctrl 4 bit 3) = the whole picture turned 180 degrees, as CRT Flip.
// 4-bit RGB from two 32 x 8 PROMs (R / G, B); char and sprite lookup PROMs.
// The program ROM (8000-FFFF) is read through the DDR3 byte port into a 2K program cache: a program read holds the CPU
// clock at the end of its cycle until the byte is in the cache.
// The tilemap row for the next line is drawn into a line buffer (rpool 7) during the current line, the sprites into the
// sprite line buffers (rpool 5 / 6); the mixer reads both.
//
// RAM pool: 0 = 1000-1FFF (sprite RAM banks at 1000 / 1100, work RAM 1200-1FFF; hiscore through port A while paused),
// 1 = 0800-0FFF video RAM, 2 = 0000-07FF colour RAM, 3 = program cache (256 x 8 bytes), 4 = 2000-203F scroll RAM,
// 5 / 6 = sprite line buffers, 7 = tilemap line buffer, 8 = program cache tags (256).

module jailbrek_board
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

    output logic [14:0] rom0_a,     // tiles (32K)
    input  logic  [7:0] rom0_d,
    output logic [15:0] rom4_a,     // sprites (64K)
    input  logic  [7:0] rom4_d,
    output logic [12:0] vlm_rom_a,  // VLM5030 speech ROM (the reachable 8K)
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

logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);

assign ce_pix = (div[2:0] == 3'd7);                 // 6.144 MHz
wire   sn_ce  = (div == 5'd31) & ~pause;            // SN76489A, 18.432 MHz / 12 = 1.536 MHz

// VLM5030 OSC: 3.579545 MHz crystal, a fractional enable from 49.152 MHz
logic [25:0] vacc = 26'd0;
logic        vlm_ce = 1'b0;
always_ff @(posedge clk) begin
    if (vacc >= 26'd49152000 - 26'd3579545) begin
        vacc   <= vacc + 26'd3579545 - 26'd49152000;
        vlm_ce <= ~pause;
    end else begin
        vacc   <= vacc + 26'd3579545;
        vlm_ce <= 1'b0;
    end
end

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

// hcnt 256-511 = screen x 0-255, vcnt 256-511 = screen line 0-255 (visible 16-239), vcnt 248-255 = lines 256-263
wire [8:0] v_line = vcnt - 9'd248;
wire [8:0] hs_on  = 9'd176 + {{4{h_adj[3]}}, h_adj, 1'b0};
wire [8:0] vs_on  = v_adj[3] ? 9'd268 + {{5{1'b1}}, v_adj} : 9'd4 + {5'd0, v_adj};
wire [8:0] vs_beg = (vs_on >= 9'd264) ? vs_on - 9'd264 : vs_on;
wire [9:0] vs_dist = (v_line >= vs_beg) ? {1'b0, v_line - vs_beg} : {1'b0, v_line} + 10'd264 - {1'b0, vs_beg};

wire raw_hblank = ~hcnt[8];
wire raw_vblank = (vcnt < 9'd272) || (vcnt >= 9'd496);
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

wire line_start = ce_pix && hcnt == 9'd128;
wire vis_start  = ce_pix && hcnt == 9'd255;                            // next pixel opens screen line vcnt[7:0]
wire irq_line   = vis_start && vcnt == 9'd496;                         // line 240 (vblank)
wire nmi_line   = vis_start && vcnt[8] && vcnt[4:0] == 5'h10;          // lines 16, 48 .. 240

// Watchdog: a write to 3300 kicks it; 182 frames (3 s) without a kick reset the CPU and the latches for a frame
logic       wd_vb = 1'b0, wd_kick;
logic [7:0] wd_cnt = 8'd0;
wire        wd_rst = wd_cnt == 8'd182;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                                wd_cnt <= 8'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)   wd_cnt <= wd_rst ? 8'd0 : wd_cnt + 8'd1;
end

// Program cache tags are cleared during the 256 clocks after reset, the CPU waiting (the RAM pool reaches this board
// only while it runs, so the sweep cannot be done during reset)
logic [8:0] c_swp = 9'd0;
wire        c_sweep = ~c_swp[8];
always_ff @(posedge clk) begin
    if (reset)        c_swp <= 9'd0;
    else if (c_sweep) c_swp <= c_swp + 9'd1;
end

wire cpu_rst = reset | wd_rst | c_sweep;

/////////////////////////////  KONAMI-1 main CPU  /////////////////////////////

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di, bus_d;
logic        cpu_rw, cpu_lic;
logic        irq_ff = 1'b0, nmi_ff = 1'b0;

// E / Q = 18.432 MHz / 12 = 1.536 MHz: 32 clocks per E cycle, fall_q at phase 23, fall_e at phase 31. The CPU's D input
// is registered once (dispatcher), so a program read stays at phase 31 until its byte was in the cache on the clock
// before (c_hit).
logic [4:0] cph = 5'd0;
logic       go = 1'b0;
logic       rom_rd, c_hit;
wire        cpu_hold = (cph == 5'd31) & ~go;
wire        fall_q   = (cph == 5'd23) & ~pause_x;
wire        fall_e   = (cph == 5'd31) & go & ~pause_x;
always_ff @(posedge clk) begin
    go <= cpu_rst | ~rom_rd | c_hit;
    if (!pause_x && !cpu_hold) cph <= cph + 5'd1;
end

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
assign m6809_0_i.nmi_n   = ~nmi_ff;
assign m6809_0_i.d       = cpu_di;
assign cpu_a   = m6809_0_o.a;
assign cpu_do  = m6809_0_o.dout;
assign cpu_rw  = m6809_0_o.rw;
assign cpu_lic = m6809_0_o.lic;

// opcode fetches (the cycle after LIC, and the byte after a 10 / 11 prefix) are decrypted; vectors are not
logic lic_q = 1'b0, pfx_q = 1'b0;
wire  op_fetch = (lic_q && cpu_a[15:4] != 12'hFFF) || pfx_q;

function automatic [7:0] k1_key(input [1:0] a31);     // address bits {A3, A1}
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

wire cs_col = cpu_a[15:11] == 5'b0000_0;            // 0000-07FF colour RAM
wire cs_vid = cpu_a[15:11] == 5'b0000_1;            // 0800-0FFF video RAM
wire cs_ram = cpu_a[15:12] == 4'h1;                 // 1000-1FFF sprite RAM banks 1000 / 1100, work RAM
wire cs_scr = cpu_a[15:6]  == 10'b0010_0000_00;     // 2000-203F 005849 scroll RAM
wire cs_ctl = cpu_a[15:3]  == 13'h0408;             // 2040-2047 005849 control (write only)
wire cs_io  = cpu_a[15:12] == 4'h3;                 // 3000-3FFF, decoded by A9-A8 (and A1-A0 at 3300)
wire io_vlc = cpu_a[15:12] == 4'h4;                 // 4000 W: VLM5030 [1] ST, [2] RST ([0] latch direction)
wire io_vld = cpu_a[15:12] == 4'h5;                 // 5000 W: VLM5030 data latch
wire io_bsy = cpu_a[15:12] == 4'h6;                 // 6000 R: VLM5030 BSY on bit 0
wire cs_rom = cpu_a[15];                            // 8000-FFFF program ROM (DDR3)

// Program ROM cache. The DDR3 port holds one 8-byte word, so a loop across a word boundary, or code reading a table,
// would refetch on nearly every access. A direct-mapped cache of 256 words (2K in rpool 3, tags {valid, A14-A11} in
// rpool 8) keeps the recent program: a miss points the port at the word (drom_a moves only then), copies its 8 bytes
// into the cache and writes the tag; the CPU waits at phase 31 until its byte is in the cache. Dead cycles put FFFF
// on the bus: the byte at FFFF is read once, then served from a register (its line is left to the vectors).
wire        a_ffff = cpu_a == 16'hFFFF;
logic [7:0] rom_ffff = 8'h00;
logic       ffff_v = 1'b0;

typedef enum logic [2:0] { C_IDLE, C_FETCH, C_FILL, C_TAG, C_WAIT } cst_t;
cst_t        c_st = C_IDLE;
logic [12:0] drom_w = 13'h1FFF;                     // the word the port holds or fetches (A15-A3)
logic  [2:0] drom_lo = 3'd0;                        // the byte being copied
logic        fe_d = 1'b0;                           // the clock after fall_e: the cache still shows the last address
logic  [7:0] ctag_q, cdat_q;

assign c_hit   = ctag_q[4] && ctag_q[3:0] == cpu_a[14:11] && !fe_d;
assign rom_rd  = cs_rom & cpu_rw & ~(a_ffff & ffff_v);
assign drom_en = ~reset;
assign drom_a  = {drom_w, drom_lo};

always_ff @(posedge clk) begin
    fe_d <= fall_e;
    case (c_st)
        C_IDLE:  if (rom_rd && !c_hit && !fe_d && !c_sweep) begin
                     drom_w  <= cpu_a[15:3];
                     drom_lo <= 3'd0;
                     c_st    <= C_FETCH;
                 end
        C_FETCH: if (drom_rdy) c_st <= C_FILL;
        C_FILL:  if (!drom_rdy)            c_st <= C_FETCH;
                 else if (drom_lo == 3'd7) c_st <= C_TAG;
                 else                      drom_lo <= drom_lo + 3'd1;
        C_TAG:   c_st <= C_WAIT;
        default: c_st <= C_IDLE;                    // C_WAIT: the read ports show the new line from the next clock
    endcase
    if (reset) c_st <= C_IDLE;

    if (reset)
        ffff_v <= 1'b0;
    else if (fall_e && rom_rd && a_ffff && c_hit) begin
        rom_ffff <= cdat_q;
        ffff_v   <= 1'b1;
    end
end

wire [10:0] cdat_aa = cpu_a[10:0];
assign pr_i[3].a_addr = {5'd0, cdat_aa};
assign pr_i[3].a_d    = 8'd0;
assign pr_i[3].a_we   = 1'b0;
assign cdat_q = pr_o[3].a_q;
wire [10:0] cdat_ba = {drom_w[7:0], drom_lo};
assign pr_i[3].b_addr = {5'd0, cdat_ba};
assign pr_i[3].b_d    = drom_q;
assign pr_i[3].b_we   = c_st == C_FILL && drom_rdy;

wire [7:0] ctag_aa = cpu_a[10:3];
assign pr_i[8].a_addr = {8'd0, ctag_aa};
assign pr_i[8].a_d    = 8'd0;
assign pr_i[8].a_we   = 1'b0;
assign ctag_q = pr_o[8].a_q;
wire [7:0] ctag_ba = c_sweep ? c_swp[7:0] : drom_w[7:0];
assign pr_i[8].b_addr = {8'd0, ctag_ba};
assign pr_i[8].b_d    = c_sweep ? 8'h00 : {3'd0, 1'b1, drom_w[11:8]};
assign pr_i[8].b_we   = c_sweep | c_st == C_TAG;

wire wr = fall_e & ~cpu_rw;

logic [10:0] tile_ram_a;
logic  [7:0] col_cpu_d, vid_cpu_d, col_d, vid_d;

wire [10:0] ram_col_aa = cpu_a[10:0];
assign pr_i[2].a_addr = {5'd0, ram_col_aa};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr;
assign col_cpu_d = pr_o[2].a_q;
wire [10:0] ram_col_ba = tile_ram_a;
assign pr_i[2].b_addr = {5'd0, ram_col_ba};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d = pr_o[2].b_q;

wire [10:0] ram_vid_aa = cpu_a[10:0];
assign pr_i[1].a_addr = {5'd0, ram_vid_aa};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_vid & wr;
assign vid_cpu_d = pr_o[1].a_q;
wire [10:0] ram_vid_ba = tile_ram_a;
assign pr_i[1].b_addr = {5'd0, ram_vid_ba};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d = pr_o[1].b_q;

logic [8:0] sbuf_a;
logic [7:0] ram_cpu_d, sbuf_d;
wire        hs_cs = hs_address[15:12] == 4'h1;
wire [11:0] ram_wk_aa = pause ? hs_address[11:0] : cpu_a[11:0];
assign pr_i[0].a_addr = {4'd0, ram_wk_aa};
assign pr_i[0].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[0].a_we   = pause ? hs_cs & hs_write : cs_ram & wr;
assign ram_cpu_d = pr_o[0].a_q;
wire [11:0] ram_wk_ba = {3'd0, sbuf_a};
assign pr_i[0].b_addr = {4'd0, ram_wk_ba};
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;
assign sbuf_d = pr_o[0].b_q;

assign hs_data_out = ram_cpu_d;

logic [5:0] scr_rd_a;
logic [7:0] scr_cpu_d, scr_d;
wire [5:0] ram_scr_aa = cpu_a[5:0];
assign pr_i[4].a_addr = {10'd0, ram_scr_aa};
assign pr_i[4].a_d    = cpu_do;
assign pr_i[4].a_we   = cs_scr & wr;
assign scr_cpu_d = pr_o[4].a_q;
wire [5:0] ram_scr_ba = scr_rd_a;
assign pr_i[4].b_addr = {10'd0, ram_scr_ba};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;
assign scr_d = pr_o[4].b_q;

logic [7:0] io_d;
always_comb begin
    case (cpu_a[9:8])
        2'b01:   io_d = dsw1;                                  // 3100 DSW2
        2'b10:   io_d = dsw2;                                  // 3200 DSW3
        2'b11:   case (cpu_a[1:0])                             // 3300-3303
                     2'd0: io_d = in0;
                     2'd1: io_d = in1;
                     2'd2: io_d = in2;
                     2'd3: io_d = dsw0;
                 endcase
        default: io_d = 8'h00;                                 // 3000: coin counters (write only)
    endcase
end

always_comb begin
    if      (cs_rom) bus_d = (a_ffff & ffff_v) ? rom_ffff : cdat_q;
    else if (cs_col) bus_d = col_cpu_d;
    else if (cs_vid) bus_d = vid_cpu_d;
    else if (cs_ram) bus_d = ram_cpu_d;
    else if (cs_scr) bus_d = scr_cpu_d;
    else if (cs_io)  bus_d = io_d;
    else if (io_bsy) bus_d = {7'd0, vlm_o.bsy};
    else             bus_d = 8'h00;
end

/////////////////////////////  005849 control, interrupts, sound writes  /////////////////////////////

// ctrl 2: [2] 1 = column scroll (Y), 0 = row scroll (X); ctrl 3: [7] blank the left / right 8 columns, [3] sprite
// bank (1 = 1100, 0 = 1000); ctrl 4: [3] flip screen, [1] IRQ enable, [0] NMI enable (clearing one drops its request).
// All cleared at reset.
logic       ctrl2 = 1'b0;
logic [1:0] ctrl3 = 2'b00;                          // {[7], [3]}
logic [2:0] ctrl4 = 3'b000;                         // {[3], [1], [0]}
logic [7:0] sn_lat = 8'h00;
logic       sn_wr = 1'b0;
logic [7:0] vlm_lat = 8'h00;
logic [1:0] vlm_ctl = 2'b00;                        // [0] ST, [1] RST

assign wd_kick = cs_io && wr && cpu_a[9:8] == 2'b11;

always_ff @(posedge clk) begin
    sn_wr <= 1'b0;
    if (cpu_rst) begin
        ctrl2   <= 1'b0;
        ctrl3   <= 2'b00;
        ctrl4   <= 3'b000;
        vlm_ctl <= 2'b00;
    end else if (wr) begin
        if (cs_ctl && cpu_a[2:0] == 3'd2) ctrl2 <= cpu_do[2];
        if (cs_ctl && cpu_a[2:0] == 3'd3) ctrl3 <= {cpu_do[7], cpu_do[3]};
        if (cs_ctl && cpu_a[2:0] == 3'd4) ctrl4 <= {cpu_do[3], cpu_do[1:0]};
        if (cs_io && cpu_a[9:8] == 2'b01) begin sn_lat <= cpu_do; sn_wr <= 1'b1; end
        if (io_vlc) vlm_ctl <= cpu_do[2:1];
        if (io_vld) vlm_lat <= cpu_do;
    end
end

// Both requests are held until the CPU clears their enable bit
always_ff @(posedge clk) begin
    if (cpu_rst || !ctrl4[1]) irq_ff <= 1'b0;
    else if (irq_line)        irq_ff <= 1'b1;

    if (cpu_rst || !ctrl4[0]) nmi_ff <= 1'b0;
    else if (nmi_line)        nmi_ff <= 1'b1;
end

wire flip = ctrl4[2] ^ crt_flip;

assign sn76489_i.rst  = reset;
assign sn76489_i.ce   = sn_ce;
assign sn76489_i.wr_n = ~sn_wr;
assign sn76489_i.cs_n = ~sn_wr;
assign sn76489_i.din  = sn_lat;

// The data latch drives the VLM5030 D pins; the speech ROM drives them while ME is low
assign vlm_i.rst   = vlm_ctl[1];
assign vlm_i.oscen = vlm_ce;
assign vlm_i.start = vlm_ctl[0];
assign vlm_i.vcu   = 1'b0;
assign vlm_i.d     = vlm_o.me_l ? vlm_lat : vlm_rom_d;
assign vlm_rom_a   = vlm_o.a[12:0];

/////////////////////////////  Tilemap: next line into the background line buffer  /////////////////////////////

// Tile n (64 x 32, by rows): video RAM = code low byte, colour RAM [7:6] code bits 9-8, [3:0] colour. Tile ROM: 32
// bytes per tile, 4 bytes per row, the left pixel in the high nibble. Each group of 16 pixels fetches its scroll pair
// (low byte at i, bit 8 at i + 0x20): i = the 8-line row (row scroll, X) or the 16-pixel column (column scroll, Y).
// Line buffer entry = {edge mask, char lookup value}; two halves (bit 8 = line parity).
typedef enum logic [2:0] { BG_IDLE, BG_S0, BG_S1, BG_S2, BG_S3, BG_PIX } bg_state_t;
bg_state_t  bg_st = BG_IDLE;
logic       bg_buf, bg_flip, bg_colm;
logic [7:0] bg_ty, bg_x, bg_scr_lo;
logic [8:0] bg_scroll;

wire [7:0] bg_sx  = bg_x ^ {8{bg_flip}};
wire [4:0] bg_si  = bg_colm ? {1'b0, bg_sx[7:4]} : bg_ty[7:3];
wire [8:0] bg_tx  = bg_colm ? {1'b0, bg_sx} : {1'b0, bg_sx} + bg_scroll;
wire [7:0] bg_tyy = bg_colm ? bg_ty + bg_scroll[7:0] : bg_ty;

logic       a_v, b_v, c_v, d_v, e_v, f_v;
logic [7:0] a_x, b_x, c_x, d_x, e_x, f_x;
logic [2:0] a_px, b_px, a_fy, b_fy;
logic       c_lo, d_lo;
logic [3:0] c_col, d_col;
logic       e_msk, f_msk;
logic [7:0] tile_clut_a;
logic [14:0] tile_rom_a;
logic [8:0] bgw_a;
logic [7:0] bgw_d;
logic       bgw_we = 1'b0;

assign rom0_a = tile_rom_a;

wire [3:0] e_pen  = d_lo ? rom0_d[3:0] : rom0_d[7:4];
wire       e_edge = ctrl3[1] && (d_x[7:3] == 5'd0 || d_x[7:3] == 5'd31);

always_ff @(posedge clk) begin
    case (bg_st)
        BG_IDLE: ;
        BG_S0: begin scr_rd_a <= {1'b0, bg_si}; bg_st <= BG_S1; end
        BG_S1: begin scr_rd_a <= {1'b1, bg_si}; bg_st <= BG_S2; end
        BG_S2: begin bg_scr_lo <= scr_d; bg_st <= BG_S3; end
        BG_S3: begin bg_scroll <= {scr_d[0], bg_scr_lo}; bg_st <= BG_PIX; end
        BG_PIX: begin
            bg_x <= bg_x + 8'd1;
            if (bg_x[3:0] == 4'd15) bg_st <= (bg_x == 8'd255) ? BG_IDLE : BG_S0;
        end
        default: bg_st <= BG_IDLE;
    endcase

    if (line_start) begin
        bg_ty   <= (vcnt[7:0] + 8'd1) ^ {8{flip}};
        bg_flip <= flip;
        bg_colm <= ctrl2;
        bg_buf  <= ~vcnt[0];
        bg_x    <= 8'd0;
        bg_st   <= BG_S0;
    end

    // tile index -> video / colour RAM -> tile ROM -> char lookup PROM -> line buffer
    a_v  <= bg_st == BG_PIX;
    a_x  <= bg_x;
    a_px <= bg_tx[2:0];
    a_fy <= bg_tyy[2:0];
    tile_ram_a <= {bg_tyy[7:3], bg_tx[8:3]};

    b_v <= a_v; b_x <= a_x; b_px <= a_px; b_fy <= a_fy;

    c_v   <= b_v;
    c_x   <= b_x;
    c_lo  <= b_px[0];
    c_col <= col_d[3:0];
    tile_rom_a <= {col_d[7:6], vid_d, b_fy, b_px[2:1]};

    d_v <= c_v; d_x <= c_x; d_lo <= c_lo; d_col <= c_col;

    e_v   <= d_v;
    e_x   <= d_x;
    e_msk <= e_edge;
    tile_clut_a <= e_edge ? 8'h00 : {d_col, e_pen};

    f_v <= e_v; f_x <= e_x; f_msk <= e_msk;

    bgw_we <= f_v;
    bgw_a  <= {bg_buf, f_x};
    bgw_d  <= {3'b000, f_msk, prom_clut_q[3:0]};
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

// Sprite RAM bank: 48 x {code, attr, x, y}; attr [7] x - 256, [6] code bit 8, [5] flip y, [4] flip x, [3:0] colour.
// Drawn from entry 0 up, so later entries are on top. Sprite ROM: 128 bytes per sprite, four 8x8 quarters in row order.
logic       rd_sel;
logic       sp_buf;
logic [7:0] lb_rd_a;
logic [7:0] lb_q0, lb_q1;
logic [7:0] lb_wr_a;
logic [3:0] lb_wr_d;
logic       lb_wr = 1'b0;
logic [7:0] clr_a;
logic       clr_wr = 1'b0;

wire clr0 = clr_wr & ~rd_sel, clr1 = clr_wr & rd_sel;
wire wr0  = lb_wr  & ~sp_buf, wr1  = lb_wr  & sp_buf;

wire [7:0] lbuf0_aa = clr0 ? clr_a : lb_wr_a;
assign pr_i[5].a_addr = {8'd0, lbuf0_aa};
assign pr_i[5].a_d    = clr0 ? 8'h00 : {4'h0, lb_wr_d};
assign pr_i[5].a_we   = clr0 | wr0;
wire [7:0] lbuf0_ba = lb_rd_a;
assign pr_i[5].b_addr = {8'd0, lbuf0_ba};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = 1'b0;
assign lb_q0 = pr_o[5].b_q;

wire [7:0] lbuf1_aa = clr1 ? clr_a : lb_wr_a;
assign pr_i[6].a_addr = {8'd0, lbuf1_aa};
assign pr_i[6].a_d    = clr1 ? 8'h00 : {4'h0, lb_wr_d};
assign pr_i[6].a_we   = clr1 | wr1;
wire [7:0] lbuf1_ba = lb_rd_a;
assign pr_i[6].b_addr = {8'd0, lbuf1_ba};
assign pr_i[6].b_d    = 8'd0;
assign pr_i[6].b_we   = 1'b0;
assign lb_q1 = pr_o[6].b_q;

wire [3:0] lb_q = rd_sel ? lb_q1[3:0] : lb_q0[3:0];

typedef enum logic [3:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_A3, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [5:0] sp_slot;
logic [7:0] sp_line;
logic       sp_bank, sp_flip;
logic [7:0] sp_attr;
logic [8:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [3:0] sp_k;

wire [8:0] sp_dy  = {1'b0, sp_line} - {1'b0, sbuf_d};
wire [3:0] sp_col = sp_attr[4] ? ~sp_k : sp_k;

logic       p_v[2], q_v[2];
logic       p_lo[2];
logic [3:0] p_col[2];
logic [8:0] p_x[2], q_x[2];
logic [15:0] spr_rom_a;
logic [7:0] spr_slut_a;

assign rom4_a      = spr_rom_a;
assign prom_slut_a = spr_slut_a;

wire [3:0] p_pen = p_lo[1] ? rom4_d[3:0] : rom4_d[7:4];

always_ff @(posedge clk) begin
    p_v[0]    <= sp_st == SP_PIX;
    p_lo[0]   <= sp_col[0];
    p_col[0]  <= sp_attr[3:0];
    p_x[0]    <= {sp_attr[7], sp_x} + {5'd0, sp_k};
    spr_rom_a <= {sp_code, sp_row[3], sp_col[3], sp_row[2:0], sp_col[2:1]};
    p_v[1] <= p_v[0]; p_lo[1] <= p_lo[0]; p_col[1] <= p_col[0]; p_x[1] <= p_x[0];
    spr_slut_a <= {p_col[1], p_pen};
    q_v[0] <= p_v[1];
    q_x[0] <= p_x[1];
    q_v[1] <= q_v[0];
    q_x[1] <= q_x[0];
    lb_wr   <= q_v[1] && !q_x[1][8] && prom_slut_q[3:0] != 4'd0;
    lb_wr_a <= q_x[1][7:0] ^ {8{sp_flip}};
    lb_wr_d <= prom_slut_q[3:0];
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin sbuf_a <= {sp_bank, sp_slot, 2'd3}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_dy[8:4] == 5'd0) begin
                sp_row <= sp_dy[3:0];
                sbuf_a <= {sp_bank, sp_slot, 2'd1};
                sp_st  <= SP_A0;
            end else if (sp_slot == 6'd47)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot + 6'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin sbuf_a <= {sp_bank, sp_slot, 2'd0}; sp_st <= SP_A1; end
        SP_A1: begin sp_attr <= sbuf_d; sbuf_a <= {sp_bank, sp_slot, 2'd2}; sp_st <= SP_A2; end
        SP_A2: begin sp_code <= {sp_attr[6], sbuf_d}; sp_st <= SP_A3; end
        SP_A3: begin
            sp_x <= sbuf_d;
            if (sp_attr[5]) sp_row <= ~sp_row;
            sp_k  <= 4'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 4'd1;
            if (sp_k == 4'd15) begin
                if (sp_slot == 6'd47)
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
        sp_flip <= flip;
        sp_buf  <= ~vcnt[0];
        sp_bank <= ctrl3[0];
        sp_slot <= 6'd0;
        sp_st   <= SP_Y0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Sprites (palette 00-0F) sit over the tilemap (palette 10-1F) except in the masked edge columns.
// Palette PROM 1: [3:0] red, [7:4] green; PROM 2: [3:0] blue; 4 bits each, no weighting.
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic [4:0] pal_a;

wire       bg_msk = bg_q[4];
wire [3:0] bg_lut = bg_q[3:0];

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
                if (bg_msk || lb_q == 4'd0) pal_a <= {1'b1, bg_lut};
                else                        pal_a <= {1'b0, lb_q};
                mix_st <= 3'd3;
            end
            3'd3: mix_st <= 3'd0;
            default: mix_st <= 3'd0;
        endcase
    end
end

assign prom_rg_a = {3'd0, pal_a};
assign prom_bl_a = {3'd0, pal_a};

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
            video_r <= {prom_rg_q[3:0], prom_rg_q[3:0]};
            video_g <= {prom_rg_q[7:4], prom_rg_q[7:4]};
            video_b <= {prom_bl_q[3:0], prom_bl_q[3:0]};
        end
    end
end

/////////////////////////////  Audio  /////////////////////////////

// SN76489A and VLM5030 summed at equal gain into the amplifier (a full-scale VLM sample = four full-scale SN
// channels); a slow DC tracker centres the sum
logic [7:0] fdiv = 8'd0;
always_ff @(posedge clk) fdiv <= fdiv + 8'd1;

wire signed [10:0] sn_snd  = sn76489_o.sound;
wire signed [9:0]  vlm_snd = vlm_o.audio;
wire signed [17:0] mix     = (18'(sn_snd) <<< 4) + (18'(vlm_snd) <<< 6);   // |mix| < 2^16
wire signed [35:0] mix_f   = 36'(mix) <<< 16;          // tracker keeps 16 fractional bits, so it settles to zero
logic signed [35:0] dc = 36'sd0;
always_ff @(posedge clk) if (fdiv == 8'd0) dc <= dc + ((mix_f - dc) >>> 12);

wire signed [19:0] ac = 20'(mix) - 20'((dc + 36'sd32768) >>> 16);   // rounded: the settled residue gives exactly 0
assign audio = ac > 20'sd32767 ? 16'sd32767 : ac < -20'sd32768 ? -16'sd32768 : ac[15:0];


endmodule
