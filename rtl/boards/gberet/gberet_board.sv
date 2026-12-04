//  Based on MAME gberet.cpp, k005849.cpp (Nicola Salmoria, hap, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Green Beret / Rush'n Attack board: Z80, SN76489A, Konami 005849 (64x32 tilemap with row scroll, 48 sprites, interrupts).
// Mr. Goemon (mg = 1) is the same board with a 2 KB ROM window at F800-FFFF: the F000 write's bits 5-7 pick one of the
// eight 2 KB slices of the program ROM's top 16 KB, held in DDR3 (drom port); the Z80 waits until the byte is in. A
// 1 KB direct-mapped copy of those slices (words in rpool 4 400-7FF, tags in rpool 3 200-27F, both unused by the board)
// keeps loops and table reads that span several 8-byte words from refetching them.
// The tilemap row for the next line is drawn into a line buffer (rpool 7) during the current line, the sprites into the
// sprite line buffers (rpool 5 / 6); the mixer reads both. Flip = both screen axes inverted (8-bit), sprites mirrored.

module gberet_board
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
    input  logic        mg,             // Mr. Goemon: ROM bank window F800-FFFF (F000 write bits 5-7)

    output logic [13:0] rom1_a,         // tiles
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,         // Z80 program 0000-BFFF
    input  logic  [7:0] rom2_d,
    output logic [15:0] rom4_a,         // sprites
    input  logic  [7:0] rom4_d,

    output logic        drom_en,        // DDR3 ROM byte port: Mr. Goemon's banked ROM (index 0 0x4C000-0x4FFFF)
    output logic [15:0] drom_a,
    input  logic  [7:0] drom_q,
    input  logic        drom_rdy,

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

    output chip_pool_pkg::z80r_i_t     z80_0_i,
    input  chip_pool_pkg::z80r_o_t     z80_0_o,
    output chip_pool_pkg::sn76489_i_t  sn76489_i,
    input  chip_pool_pkg::sn76489_o_t  sn76489_o,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic  [7:0] prom_clut_a,
    input  logic  [7:0] prom_clut_q,
    output logic  [7:0] prom_slut_a,
    input  logic  [7:0] prom_slut_q,
    output logic  [4:0] prom_pal_a,
    input  logic  [7:0] prom_pal_q,

    output logic signed [15:0] audio
);

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

assign ce_pix = (div[2:0] == 3'd7);                 // 6.144 MHz
wire   cpu_ce = (div[3:0] == 4'd15) & ~pause;       // 3.072 MHz
wire   sn_ce  = (div == 5'd31) & ~pause;            // 1.536 MHz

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
wire nmi_line     = line_start && vcnt[8] && vcnt[4:0] == 5'h10;       // lines 16, 48 .. 240

// Watchdog (TA7900S): F600 write kicks it; 128 frames without a kick resets the board
logic       wd_vb = 1'b0, wd_kick;
logic [7:0] wd_cnt = 8'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                                wd_cnt <= 8'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)   wd_cnt <= wd_cnt + 8'd1;
end
wire wd_rst  = wd_cnt[7];
wire cpu_rst = reset | wd_rst;

/////////////////////////////  Z80  /////////////////////////////

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di;
logic        cpu_mreq_n, cpu_wr_n, cpu_rfsh_n;
logic        irq_ff = 1'b0, firq_ff = 1'b0, nmi_ff = 1'b0;

assign z80_0_i.reset_n = ~wd_rst;
assign z80_0_i.ce    = cpu_ce;
assign z80_0_i.int_n = ~(irq_ff | firq_ff);
assign z80_0_i.nmi_n = ~nmi_ff;
assign z80_0_i.di    = cpu_di;
assign cpu_a      = z80_0_o.a;
assign cpu_do     = z80_0_o.dout;
assign cpu_mreq_n = z80_0_o.mreq_n;
assign cpu_wr_n   = z80_0_o.wr_n;
assign cpu_rfsh_n = z80_0_o.rfsh_n;

wire mem    = ~cpu_mreq_n & cpu_rfsh_n;
wire cs_rom = mem && cpu_a[15:14] != 2'b11;                 // 0000-BFFF
wire cs_col = mem && cpu_a[15:11] == 5'b1100_0;             // C000-C7FF colour RAM
wire cs_vid = mem && cpu_a[15:11] == 5'b1100_1;             // C800-CFFF video RAM
wire cs_spr = mem && cpu_a[15:9]  == 7'b1101_000;           // D000-D1FF sprite RAM banks
wire cs_ram = mem && cpu_a[15:12] == 4'hD && !cs_spr;       // D200-DFFF work RAM
wire cs_scr = mem && cpu_a[15:6]  == 10'b1110_0000_00;      // E000-E03F 005849 scroll RAM
wire cs_ctl = mem && cpu_a[15:3]  == 13'h1C08;              // E040-E047 005849 control
wire cs_bank = mg && mem && cpu_a[15:11] == 5'b1111_1;      // Mr. Goemon: F800-FFFF ROM bank window (read only)
wire cs_io  = mem && cpu_a[15:12] == 4'hF && !cs_bank;      // F000-FFFF (Mr. Goemon F000-F7FF), decoded by A10-A9

assign rom2_a = cpu_a;

// Mr. Goemon ROM window: slice n = program ROM C000 + n x 0800 (2 KB steps), held in DDR3 (the image keeps the
// 64 KB program 1:1). Window word w = {bank, A10-A3} is cached in line w[6:0] with tag {valid, w[10:7]}. A read looks
// the line up (the CPU address is on both RAM ports from its first clock, so the tag / byte are there on the second);
// a miss copies the whole word from the DDR3 port (drom_a = {w, byte}: one fetch, then a byte per clock, starting with
// the wanted byte, which goes to the CPU at once) into the line. The Z80 stays in T2 (WAIT_n low) until its byte is
// latched. The tags are cleared after each reset, on clocks the CPU leaves the sprite RAM port alone.
logic  [2:0] rom_bank = 3'd0;                       // F000 write bits 5-7 (bits 0-1 are the coin counters)
logic        bank_rd_d = 1'b0, bank_v = 1'b0;
logic  [7:0] bank_d = 8'hFF;
logic        c_fill = 1'b0;                         // copying word c_w into its line
logic [10:0] c_w = 11'd0;
logic  [2:0] c_j = 3'd0, c_b = 3'd0;                // byte being copied, byte the CPU wants (copied first)
logic  [7:0] c_clr = 8'd0;                          // tag clear: [7] = done
wire         bank_rd = cs_bank & cpu_wr_n;
wire         c_busy  = c_fill | ~c_clr[7];
wire         c_step  = c_fill & drom_rdy & ~cs_spr & ~cs_scr;   // both RAM ports free (always, in practice)
wire         c_last  = c_j + 3'd1 == c_b;
wire         c_hit   = pr_o[3].a_q[4:0] == {1'b1, rom_bank, cpu_a[10]};

always_ff @(posedge clk) begin
    bank_rd_d <= bank_rd & ~c_busy;
    if (reset)                           c_clr <= 8'd0;
    else if (mg && !c_clr[7] && !cs_spr) c_clr <= c_clr + 8'd1;
    if (!bank_rd)
        bank_v <= 1'b0;
    else if (bank_rd_d && !c_busy && !bank_v) begin
        if (c_hit) begin
            bank_v <= 1'b1;
            bank_d <= pr_o[4].a_q;
        end else begin
            c_fill <= 1'b1;
            c_w    <= {rom_bank, cpu_a[10:3]};
            c_j    <= cpu_a[2:0];
            c_b    <= cpu_a[2:0];
        end
    end
    if (c_step) begin
        c_j <= c_j + 3'd1;
        if (c_last) c_fill <= 1'b0;
        if (c_j == c_b && bank_rd && !bank_v) begin
            bank_v <= 1'b1;
            bank_d <= drom_q;
        end
    end
    if (reset) c_fill <= 1'b0;
end

// rpool 3 / 4 port A: the CPU's sprite / scroll RAM port, the cache's while the CPU is elsewhere (Mr. Goemon only)
wire        c_own3 = mg & ~cs_spr;
wire        c_own4 = mg & ~cs_scr;
wire [10:0] c_tag_a = {4'b0100, ~c_clr[7] ? c_clr[6:0] : c_fill ? c_w[6:0] : cpu_a[9:3]};
wire  [7:0] c_tag_d = {3'd0, c_clr[7], c_w[10:7]};
wire        c_tag_we = ~c_clr[7] | (c_step & c_last);
wire [10:0] c_dat_a = {1'b1, c_fill ? {c_w[6:0], c_j} : cpu_a[9:0]};

assign drom_en        = mg & ~reset;
assign drom_a         = {2'b11, c_w, c_j};
assign z80_0_i.wait_n = ~(bank_rd & ~bank_v);

wire wr_strobe = mem & ~cpu_wr_n;
logic wr_d = 1'b0;
always_ff @(posedge clk) wr_d <= wr_strobe;
wire wr_edge = wr_strobe & ~wr_d;

logic [10:0] tile_ram_a;
logic  [7:0] col_cpu_d, vid_cpu_d, col_d, vid_d;

wire [10:0] ram_col_aa = cpu_a[10:0];
assign pr_i[2].a_addr = {5'd0, ram_col_aa};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr_strobe;
assign col_cpu_d = pr_o[2].a_q;
wire [10:0] ram_col_ba = tile_ram_a;
assign pr_i[2].b_addr = {5'd0, ram_col_ba};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d = pr_o[2].b_q;

wire [10:0] ram_vid_aa = cpu_a[10:0];
assign pr_i[1].a_addr = {5'd0, ram_vid_aa};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_vid & wr_strobe;
assign vid_cpu_d = pr_o[1].a_q;
wire [10:0] ram_vid_ba = tile_ram_a;
assign pr_i[1].b_addr = {5'd0, ram_vid_ba};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d = pr_o[1].b_q;

logic [8:0] sbuf_a;
logic [7:0] spr_cpu_d, sbuf_d;
wire [8:0] ram_spr_aa = cpu_a[8:0];
assign pr_i[3].a_addr = c_own3 ? {5'd0, c_tag_a} : {7'd0, ram_spr_aa};
assign pr_i[3].a_d    = c_own3 ? c_tag_d : cpu_do;
assign pr_i[3].a_we   = c_own3 ? mg & c_tag_we : cs_spr & wr_strobe;
assign spr_cpu_d = pr_o[3].a_q;
wire [8:0] ram_spr_ba = sbuf_a;
assign pr_i[3].b_addr = {7'd0, ram_spr_ba};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign sbuf_d = pr_o[3].b_q;

logic [5:0] scr_rd_a;
logic [7:0] scr_cpu_d, scr_d;
wire [5:0] ram_scr_aa = cpu_a[5:0];
assign pr_i[4].a_addr = c_own4 ? {5'd0, c_dat_a} : {10'd0, ram_scr_aa};
assign pr_i[4].a_d    = c_own4 ? drom_q : cpu_do;
assign pr_i[4].a_we   = c_own4 ? c_step : cs_scr & wr_strobe;
assign scr_cpu_d = pr_o[4].a_q;
wire [5:0] ram_scr_ba = scr_rd_a;
assign pr_i[4].b_addr = {10'd0, ram_scr_ba};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;
assign scr_d = pr_o[4].b_q;

logic [7:0] ram_cpu_d;
wire        hs_cs = hs_address[15:12] == 4'hD;
wire [11:0] ram_work_aa = cpu_a[11:0];
assign pr_i[0].a_addr = {4'd0, ram_work_aa};
assign pr_i[0].a_d    = cpu_do;
assign pr_i[0].a_we   = cs_ram & wr_strobe;
assign ram_cpu_d = pr_o[0].a_q;
wire [11:0] ram_work_ba = hs_address[11:0];
assign pr_i[0].b_addr = {4'd0, ram_work_ba};
assign pr_i[0].b_d    = hs_data_in;
assign pr_i[0].b_we   = hs_cs & hs_write;
assign hs_data_out = pr_o[0].b_q;

logic [7:0] io_d;
always_comb begin
    case (cpu_a[10:9])
        2'b01:   io_d = dsw1;                                  // F200
        2'b10:   io_d = dsw2;                                  // F400
        2'b11:   case (cpu_a[1:0])                             // F600-F603
                     2'd0: io_d = dsw0;
                     2'd1: io_d = in2;
                     2'd2: io_d = in1;
                     2'd3: io_d = in0;
                 endcase
        default: io_d = 8'hFF;
    endcase
end

always_comb begin
    if      (cs_rom) cpu_di = rom2_d;
    else if (cs_col) cpu_di = col_cpu_d;
    else if (cs_vid) cpu_di = vid_cpu_d;
    else if (cs_spr) cpu_di = spr_cpu_d;
    else if (cs_ram) cpu_di = ram_cpu_d;
    else if (cs_scr) cpu_di = scr_cpu_d;
    else if (cs_bank) cpu_di = bank_d;
    else if (cs_io)  cpu_di = io_d;
    else             cpu_di = 8'hFF;
end

/////////////////////////////  005849 control, interrupts, sound writes  /////////////////////////////

// ctrl 3: [7] blank the screen's left / right 8 columns, [3] sprite bank (1 = D000, 0 = D100)
// ctrl 4: [3] flip screen, [2] FIRQ enable, [1] IRQ enable, [0] NMI enable; clearing an enable drops its request
logic [7:0] ctrl3 = 8'h00, ctrl4 = 8'h00;
logic [7:0] sound_latch = 8'h00;
logic       sn_wr = 1'b0;
logic       frame_odd = 1'b0;

assign wd_kick = cs_io && wr_edge && cpu_a[10:9] == 2'b11;

always_ff @(posedge clk) begin
    sn_wr <= 1'b0;
    if (cpu_rst) begin
        ctrl3       <= 8'h00;
        ctrl4       <= 8'h00;
        sound_latch <= 8'h00;
        rom_bank    <= 3'd0;
    end else if (wr_edge) begin
        if (mg && cs_io && cpu_a[10:9] == 2'b00) rom_bank <= cpu_do[7:5];
        if (cs_ctl && cpu_a[2:0] == 3'd3) ctrl3 <= cpu_do;
        if (cs_ctl && cpu_a[2:0] == 3'd4) ctrl4 <= cpu_do;
        if (cs_io && cpu_a[10:9] == 2'b01) sound_latch <= cpu_do;
        if (cs_io && cpu_a[10:9] == 2'b10) sn_wr <= 1'b1;
    end
end

always_ff @(posedge clk) begin
    if (vblank_start) frame_odd <= ~frame_odd;

    if (cpu_rst || !ctrl4[1])  irq_ff <= 1'b0;
    else if (vblank_start)     irq_ff <= 1'b1;

    if (cpu_rst || !ctrl4[2])          firq_ff <= 1'b0;
    else if (vblank_start && frame_odd) firq_ff <= 1'b1;

    if (cpu_rst || !ctrl4[0])  nmi_ff <= 1'b0;
    else if (nmi_line)         nmi_ff <= 1'b1;
end

wire flip = ctrl4[3] ^ crt_flip;

assign sn76489_i.rst  = reset;
assign sn76489_i.ce   = sn_ce;
assign sn76489_i.wr_n = ~sn_wr;
assign sn76489_i.cs_n = ~sn_wr;
assign sn76489_i.din  = sound_latch;

/////////////////////////////  Tilemap: next line into the background line buffer  /////////////////////////////

// Line buffer entry = {mask, category, colour lookup value}; two halves (bit 8 = line parity)
typedef enum logic [2:0] { BG_IDLE, BG_S0, BG_S1, BG_S2, BG_S3, BG_PIX } bg_state_t;
bg_state_t  bg_st = BG_IDLE;
logic       bg_buf;
logic [7:0] bg_ty;
logic [7:0] bg_scr_lo;
logic [8:0] bg_scroll;
logic [8:0] bg_x;

wire [7:0] bg_sx = bg_x[7:0] ^ {8{flip}};
wire [8:0] bg_tx = {1'b0, bg_sx} + bg_scroll;

logic       a_v, b_v, c_v, d_v, e_v, f_v;
logic [7:0] a_x, b_x, c_x, d_x, e_x, f_x;
logic [2:0] a_px, b_px;
logic       c_lo, d_lo;
logic [3:0] c_col, d_col;
logic       c_cat, d_cat, e_cat, f_cat;
logic       e_msk, f_msk;
logic [7:0] tile_clut_a;
logic [13:0] tile_rom_a;
logic [8:0] bgw_a;
logic [7:0] bgw_d;
logic       bgw_we = 1'b0;

assign rom1_a = tile_rom_a;

wire [2:0] c_fx  = b_px ^ {3{col_d[4]}};
wire [2:0] c_fy  = bg_ty[2:0] ^ {3{col_d[5]}};
wire [3:0] e_pen = d_lo ? rom1_d[3:0] : rom1_d[7:4];
wire       e_edge = ctrl3[7] && (d_x[7:3] == 5'd0 || d_x[7:3] == 5'd31);

always_ff @(posedge clk) begin
    case (bg_st)
        BG_IDLE: ;
        BG_S0: begin scr_rd_a <= {1'b0, bg_ty[7:3]}; bg_st <= BG_S1; end
        BG_S1: begin scr_rd_a <= {1'b1, bg_ty[7:3]}; bg_st <= BG_S2; end
        BG_S2: begin bg_scr_lo <= scr_d; bg_st <= BG_S3; end
        BG_S3: begin bg_scroll <= {scr_d[0], bg_scr_lo}; bg_x <= 9'd0; bg_st <= BG_PIX; end
        BG_PIX: begin
            bg_x <= bg_x + 9'd1;
            if (bg_x == 9'd255) bg_st <= BG_IDLE;
        end
        default: bg_st <= BG_IDLE;
    endcase

    if (line_start) begin
        bg_ty  <= (vcnt[7:0] + 8'd1) ^ {8{flip}};
        bg_buf <= ~vcnt[0];
        bg_st  <= BG_S0;
    end

    // tile index -> video / colour RAM -> tile ROM -> colour lookup PROM -> line buffer
    a_v  <= bg_st == BG_PIX;
    a_x  <= bg_x[7:0];
    a_px <= bg_tx[2:0];
    tile_ram_a <= {bg_ty[7:3], bg_tx[8:3]};

    b_v <= a_v; b_x <= a_x; b_px <= a_px;

    c_v   <= b_v;
    c_x   <= b_x;
    c_lo  <= c_fx[0];
    c_col <= col_d[3:0];
    c_cat <= col_d[7];
    tile_rom_a <= {col_d[6], vid_d, c_fy, c_fx[2:1]};

    d_v <= c_v; d_x <= c_x; d_lo <= c_lo; d_col <= c_col; d_cat <= c_cat;

    e_v   <= d_v;
    e_x   <= d_x;
    e_cat <= d_cat;
    e_msk <= e_edge;
    tile_clut_a <= e_edge ? 8'h00 : {d_col, e_pen};

    f_v <= e_v; f_x <= e_x; f_cat <= e_cat; f_msk <= e_msk;

    bgw_we <= f_v;
    bgw_a  <= {bg_buf, f_x};
    bgw_d  <= {2'b00, f_msk, f_cat, prom_clut_q[3:0]};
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

// Sprite RAM: 48 x {code, attr, x, y}; attr [7] x - 256, [6] code bit 8, [5] flip y, [4] flip x, [3:0] colour; y 0 = off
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
logic       sp_bank;
logic [7:0] sp_attr;
logic [8:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

wire [8:0] sp_dy  = {1'b0, sp_line} - {1'b0, sbuf_d};
wire [3:0] sp_col = sp_attr[4] ? ~sp_k[3:0] : sp_k[3:0];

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
    p_x[0]    <= {sp_attr[7], sp_x} + {5'd0, sp_k[3:0]};
    spr_rom_a <= {sp_code, sp_row[3], sp_col[3], sp_row[2:0], sp_col[2:1]};
    p_v[1] <= p_v[0]; p_lo[1] <= p_lo[0]; p_col[1] <= p_col[0]; p_x[1] <= p_x[0];
    spr_slut_a <= {p_col[1], p_pen};
    q_v[0] <= p_v[1];
    q_x[0] <= p_x[1];
    q_v[1] <= q_v[0];
    q_x[1] <= q_x[0];
    lb_wr   <= q_v[1] && !q_x[1][8] && prom_slut_q[3:0] != 4'd0;
    lb_wr_a <= q_x[1][7:0] ^ {8{flip}};
    lb_wr_d <= {4'd0, prom_slut_q[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin sbuf_a <= {sp_bank, sp_slot, 2'd3}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sbuf_d != 8'd0 && sp_dy[8:4] == 5'd0) begin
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
            sp_k  <= 5'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 5'd1;
            if (sp_k == 5'd15) begin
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
        sp_buf  <= ~vcnt[0];
        sp_bank <= ~ctrl3[3];
        sp_slot <= 6'd0;
        sp_st   <= SP_Y0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Tile pixels of category 0 with a non-zero lookup value sit over the sprites; category 1 tiles sit under them.
// Palette 00-0F = sprites, 10-1F = tiles.
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic [4:0] pal_a;

wire       bg_msk = bg_q[5];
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
                if (bg_msk || (!bg_cat && bg_lut != 4'd0) || sp_lut == 4'd0) pal_a <= {1'b1, bg_lut};
                else                                                        pal_a <= {1'b0, sp_lut};
                mix_st <= 3'd3;
            end
            3'd3: mix_st <= 3'd0;
            default: mix_st <= 3'd0;
        endcase
    end
end

assign prom_pal_a = pal_a;

function automatic [7:0] dac3(input [2:0] b);
    dac3 = (b[0] ? 8'h21 : 8'h00) + (b[1] ? 8'h47 : 8'h00) + (b[2] ? 8'h97 : 8'h00);
endfunction

function automatic [7:0] dac2(input [1:0] b);
    dac2 = (b[0] ? 8'h52 : 8'h00) + (b[1] ? 8'hAD : 8'h00);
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

/////////////////////////////  Audio  /////////////////////////////

// One SN76489A straight to the amplifier; a slow DC tracker centres it
logic [7:0] fdiv = 8'd0;
always_ff @(posedge clk) fdiv <= fdiv + 8'd1;

wire signed [10:0] sn_snd = sn76489_o.sound;
wire signed [31:0] sn_x   = 32'(sn_snd) <<< 5;
wire signed [47:0] sn_xf  = 48'(sn_x) <<< 16;          // tracker keeps 16 fractional bits, so it settles to zero
logic signed [47:0] dc = 48'sd0;
always_ff @(posedge clk) if (fdiv == 8'd0) dc <= dc + ((sn_xf - dc) >>> 12);

wire signed [31:0] ac = sn_x - 32'(dc >>> 16);
assign audio = ac > 32'sd32767 ? 16'sd32767 : ac < -32'sd32768 ? -16'sd32768 : ac[15:0];

assign pr_i[8] = '0;

endmodule
