//  Based on MAME shaolins.cpp (Allard van der Bas, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Kicker / Shao-lin's Road board (GX477): MC6809E at 1.536 MHz, two SN76489A (1.536 / 3.072 MHz) written by the 6809,
// 32x32 tilemap (512 8x8 4bpp chars) with per-column vertical scroll on columns 4-31, 24 16x16 sprites, 256-entry
// RGB PROM palette with an 8-way palette bank. IRQ at line 240 (held until the vector fetch), NMI every 32 lines
// (16, 48 .. 240) while enabled.
// Tiles are fetched per pixel; sprites are drawn one line ahead into the sprite line buffers.
// The screen flip register turns the tilemap only (the program places the sprites itself); CRT Flip turns both.
//
// RAM pool: 1 = video RAM 3C00-3FFF, 2 = colour RAM 3800-3BFF, 3 = sprite RAM bank 2 2800-2BFF (port A: hiscore while
// paused), 4 = sprite RAM bank 1 3000-33FF, 5 / 6 = sprite line buffers; 0, 7, 8 unused.

module shaolins_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [7:0] in0,            // SYSTEM
    input  logic  [7:0] in1,            // P1
    input  logic  [7:0] in2,            // P2
    input  logic  [7:0] dsw0,           // DSW1
    input  logic  [7:0] dsw1,           // DSW2
    input  logic  [7:0] dsw2,           // DSW3

    output logic [14:0] rom0_a,         // sprites
    input  logic  [7:0] rom0_d,
    output logic [13:0] rom1_a,         // tiles
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,         // 6809 program 6000-FFFF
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

    output chip_pool_pkg::m6809_i_t    m6809_0_i,
    input  chip_pool_pkg::m6809_o_t    m6809_0_o,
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
wire pause_x = pause | (|pause_d);

assign ce_pix = (div[2:0] == 3'd7);                 // 6.144 MHz
wire   fall_q = (div == 5'd23) & ~pause_x;          // 6809 E = 1.536 MHz
wire   fall_e = (div == 5'd31) & ~pause_x;
wire   sn1_ce = (div == 5'd31) & ~pause;            // 1.536 MHz
wire   sn2_ce = (div[3:0] == 4'd15) & ~pause;       // 3.072 MHz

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

// hcnt 256-511 = screen x 0-255, vcnt 256-511 = screen line 0-255 (visible 16-239), vcnt 248-255 = lines 256-263.
// A line's count starts at its first visible pixel (hcnt 256), as the beam position the 6809 reads at 0200.
wire [8:0] v_line = vcnt - 9'd248;
wire [8:0] hs_on  = 9'd176 + {{4{h_adj[3]}}, h_adj, 1'b0};
wire [8:0] vs_on  = v_adj[3] ? 9'd268 + {{5{1'b1}}, v_adj} : 9'd4 + {5'd0, v_adj};
wire [8:0] vs_beg = (vs_on >= 9'd264) ? vs_on - 9'd264 : vs_on;
wire [9:0] vs_dist = (v_line >= vs_beg) ? {1'b0, v_line - vs_beg} : {1'b0, v_line} + 10'd264 - {1'b0, vs_beg};

wire raw_hblank = ~hcnt[8];
wire raw_vblank = (vcnt < 9'd272) || (vcnt >= 9'd496);
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

wire [8:0] s_cur  = vcnt[8] ? {1'b0, vcnt[7:0]} : vcnt + 9'd8;
wire [8:0] s_prev = (s_cur == 9'd0) ? 9'd263 : s_cur - 9'd1;
wire [7:0] vpos   = hcnt[8] ? s_cur[7:0] : s_prev[7:0];

wire line_start = ce_pix && hcnt == 9'd128;
wire vis_start  = ce_pix && hcnt == 9'd255;                            // next pixel opens screen line s_cur
wire irq_line   = vis_start && vcnt == 9'd496;                         // line 240
wire nmi_line   = vis_start && vcnt[8] && vcnt[4:0] == 5'h10;          // lines 16, 48 .. 240

// Watchdog (TA7900S): a write to 0100 kicks it; 128 frames without a kick resets the CPU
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
logic  [5:0] nmi_cnt = 6'd0;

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
assign m6809_0_i.nmi_n   = nmi_cnt == 6'd0;
assign m6809_0_i.d       = cpu_di;
assign cpu_a  = m6809_0_o.a;
assign cpu_do = m6809_0_o.dout;
assign cpu_rw = m6809_0_o.rw;

wire io_nmi  = cpu_a[15:8] == 8'h00;                // 0000 W: [0] flip, [1] NMI enable, [3] / [4] coin counters
wire io_wd   = cpu_a[15:8] == 8'h01;                // 0100 W: watchdog
wire io_beam = cpu_a[15:8] == 8'h02;                // 0200-02FF R: beam line
wire io_sn1  = cpu_a[15:8] == 8'h03;                // 0300 W: SN76489A #1
wire io_sn2  = cpu_a[15:8] == 8'h04;                // 0400 W: SN76489A #2
wire io_dsw2 = cpu_a[15:8] == 8'h05;
wire io_dsw3 = cpu_a[15:8] == 8'h06;
wire io_inp  = cpu_a[15:8] == 8'h07;                // 0700 SYSTEM, 0701 P1, 0702 P2, 0703 DSW1
wire io_pal  = cpu_a[15:8] == 8'h18;                // 1800 W: palette bank
wire io_scr  = cpu_a[15:8] == 8'h20;                // 2000 W: column scroll
wire cs_spa  = cpu_a[15:10] == 6'b0010_10;          // 2800-2BFF sprite RAM bank 2
wire cs_spb  = cpu_a[15:10] == 6'b0011_00;          // 3000-33FF sprite RAM bank 1
wire cs_col  = cpu_a[15:10] == 6'b0011_10;          // 3800-3BFF colour RAM
wire cs_vid  = cpu_a[15:10] == 6'b0011_11;          // 3C00-3FFF video RAM
wire cs_rom  = cpu_a[15:14] != 2'b00;               // 4000-FFFF (4000-5FFF empty, reads 0)

assign rom2_a = cpu_a;

wire wr = fall_e & ~cpu_rw;

logic [9:0] tile_ram_a;
logic [7:0] vid_cpu_d, col_cpu_d, vid_d, col_d;

wire [9:0] ram_vid_aa = cpu_a[9:0];
assign pr_i[1].a_addr = {6'd0, ram_vid_aa};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_vid & wr;
assign vid_cpu_d = pr_o[1].a_q;
wire [9:0] ram_vid_ba = tile_ram_a;
assign pr_i[1].b_addr = {6'd0, ram_vid_ba};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d = pr_o[1].b_q;

wire [9:0] ram_col_aa = cpu_a[9:0];
assign pr_i[2].a_addr = {6'd0, ram_col_aa};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr;
assign col_cpu_d = pr_o[2].a_q;
wire [9:0] ram_col_ba = tile_ram_a;
assign pr_i[2].b_addr = {6'd0, ram_col_ba};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d = pr_o[2].b_q;

logic [5:0] obj_a;
logic [7:0] spa_cpu_d, spb_cpu_d, spa_d, spb_d;
wire        hs_cs = hs_address[15:10] == 6'b0010_10;

wire [9:0] ram_spa_aa = pause ? hs_address[9:0] : cpu_a[9:0];
assign pr_i[3].a_addr = {6'd0, ram_spa_aa};
assign pr_i[3].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[3].a_we   = pause ? hs_cs & hs_write : cs_spa & wr;
assign spa_cpu_d = pr_o[3].a_q;
wire [9:0] ram_spa_ba = {4'd0, obj_a};
assign pr_i[3].b_addr = {6'd0, ram_spa_ba};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign spa_d = pr_o[3].b_q;

assign hs_data_out = spa_cpu_d;

wire [9:0] ram_spb_aa = cpu_a[9:0];
assign pr_i[4].a_addr = {6'd0, ram_spb_aa};
assign pr_i[4].a_d    = cpu_do;
assign pr_i[4].a_we   = cs_spb & wr;
assign spb_cpu_d = pr_o[4].a_q;
wire [9:0] ram_spb_ba = {4'd0, obj_a};
assign pr_i[4].b_addr = {6'd0, ram_spb_ba};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;
assign spb_d = pr_o[4].b_q;

logic [7:0] inp_d;
always_comb begin
    case (cpu_a[1:0])
        2'd0: inp_d = in0;
        2'd1: inp_d = in1;
        2'd2: inp_d = in2;
        2'd3: inp_d = dsw0;
    endcase
end

always_comb begin
    if      (cs_rom)  cpu_di = rom2_d;
    else if (cs_vid)  cpu_di = vid_cpu_d;
    else if (cs_col)  cpu_di = col_cpu_d;
    else if (cs_spa)  cpu_di = spa_cpu_d;
    else if (cs_spb)  cpu_di = spb_cpu_d;
    else if (io_inp)  cpu_di = inp_d;
    else if (io_dsw2) cpu_di = dsw1;
    else if (io_dsw3) cpu_di = dsw2;
    else if (io_beam) cpu_di = vpos;
    else              cpu_di = 8'h00;
end

/////////////////////////////  Control registers, interrupts, sound writes  /////////////////////////////

logic [1:0] nmi_reg = 2'b00;                        // [0] flip, [1] NMI enable (bits 3 / 4: coin counters)
logic [2:0] pal_bank = 3'd0;
logic [7:0] scroll = 8'h00;
logic [7:0] sn_d[2];
logic [1:0] sn_wr = 2'b00;

assign wd_kick = io_wd & wr;

always_ff @(posedge clk) begin
    sn_wr <= 2'b00;
    if (cpu_rst) begin
        nmi_reg  <= 2'b00;
        pal_bank <= 3'd0;
        scroll   <= 8'h00;
    end else if (wr) begin
        if (io_nmi) nmi_reg  <= cpu_do[1:0];
        if (io_pal) pal_bank <= cpu_do[2:0];
        if (io_scr) scroll   <= cpu_do;
        if (io_sn1) begin sn_d[0] <= cpu_do; sn_wr[0] <= 1'b1; end
        if (io_sn2) begin sn_d[1] <= cpu_do; sn_wr[1] <= 1'b1; end
    end
end

// IRQ is held until the 6809 fetches the IRQ vector (FFF8); NMI is a 64-clock low pulse
always_ff @(posedge clk) begin
    if (cpu_rst)                                 irq_ff <= 1'b0;
    else if (irq_line)                           irq_ff <= 1'b1;
    else if (fall_e && cpu_rw && cpu_a == 16'hFFF8) irq_ff <= 1'b0;

    if (cpu_rst)                       nmi_cnt <= 6'd0;
    else if (nmi_line && nmi_reg[1])   nmi_cnt <= 6'd63;
    else if (nmi_cnt != 6'd0)          nmi_cnt <= nmi_cnt - 6'd1;
end

wire tflip = nmi_reg[0] ^ crt_flip;                 // tilemap: both axes
wire sfy   = nmi_reg[0];                            // sprites: one line up when the screen is flipped

genvar gi;
generate
    for (gi = 0; gi < 2; gi = gi + 1) begin : g_sn
        assign sn76489_i[gi].rst  = reset;
        assign sn76489_i[gi].ce   = gi == 0 ? sn1_ce : sn2_ce;
        assign sn76489_i[gi].wr_n = ~sn_wr[gi];
        assign sn76489_i[gi].cs_n = ~sn_wr[gi];
        assign sn76489_i[gi].din  = sn_d[gi];
    end
endgenerate

/////////////////////////////  Tilemap, fetched per pixel  /////////////////////////////

// Phases of a pixel (div[2:0]): 0 tile index -> video / colour RAM, 2 low plane byte, 3 high plane byte,
// 4 / 5 bytes back -> char lookup, 7 lookup value.
wire [2:0] ph = div[2:0];

wire [7:0] lx = hcnt[7:0] ^ {8{tflip}};
wire [7:0] ly = vcnt[7:0] ^ {8{tflip}};
wire [7:0] ty = (lx[7:5] != 3'd0) ? ly + scroll + 8'd1 : ly;    // columns 4-31 scroll

logic [2:0] t_x, t_y;
logic [8:0] t_code;
logic [3:0] t_col;
logic [7:0] t_lo;
logic [13:0] tile_rom_a;
logic [7:0] clut_a;

assign rom1_a      = tile_rom_a;
assign prom_clut_a = clut_a;

wire [1:0] t_b   = t_x[1:0];
wire [3:0] t_pen = {rom1_d[3 - t_b], rom1_d[7 - t_b], t_lo[3 - t_b], t_lo[7 - t_b]};

always_ff @(posedge clk) begin
    case (ph)
        3'd0: begin
            tile_ram_a <= {ty[7:3], lx[7:3]};
            t_x <= lx[2:0];
            t_y <= ty[2:0];
        end
        3'd2: begin
            t_code     <= {col_d[6], vid_d};
            t_col      <= col_d[3:0];
            t_y        <= t_y ^ {3{col_d[5]}};
            tile_rom_a <= {1'b0, col_d[6], vid_d, t_x[2], t_y ^ {3{col_d[5]}}};
        end
        3'd3: tile_rom_a <= {1'b1, t_code, t_x[2], t_y};
        3'd4: t_lo <= rom1_d;
        3'd5: clut_a <= {t_col, t_pen};
        default: ;
    endcase
end

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite RAM, slot n (0-23): bank 2 [2n] = attr ([7] flip y, [6] = 0: flip x, [3:0] colour), [2n+1] = y;
// bank 1 [2n] = x, [2n+1] = code. y on screen = 241 - y (one less when flipped). Slot 0 is on top.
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

typedef enum logic [2:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [4:0] sp_slot;
logic [7:0] sp_line;
logic       sp_sfy;
logic       sp_nfx;                                 // attr [6]: 0 = flip x
logic [3:0] sp_c;                                   // attr [3:0]: colour
logic [7:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;                                   // [4:1] pixel, [0] 0 = low plane byte, 1 = high

wire [7:0] sp_dy  = sp_line + spa_d + 8'd15 + {7'd0, sp_sfy};
wire [3:0] sp_col = sp_nfx ? sp_k[4:1] : ~sp_k[4:1];

logic       pv[5];
logic [1:0] pb[3];
logic [3:0] pc[3];
logic [8:0] px[5];
logic [7:0] p_lo;
logic [14:0] spr_rom_a;
logic [7:0] slut_a;

assign rom0_a      = spr_rom_a;
assign prom_slut_a = slut_a;

wire [3:0] p_pen = {rom0_d[3 - pb[2]], rom0_d[7 - pb[2]], p_lo[3 - pb[2]], p_lo[7 - pb[2]]};

always_ff @(posedge clk) begin
    pv[0] <= sp_st == SP_PIX && !sp_k[0];
    pb[0] <= sp_col[1:0];
    pc[0] <= sp_c;
    px[0] <= {1'b0, sp_x} + {5'd0, sp_k[4:1]};
    spr_rom_a <= {sp_k[0], sp_code, sp_row[3], sp_col[3:2], sp_row[2:0]};
    pv[1] <= pv[0]; pb[1] <= pb[0]; pc[1] <= pc[0]; px[1] <= px[0];
    if (pv[1]) p_lo <= rom0_d;
    pv[2] <= pv[1]; pb[2] <= pb[1]; pc[2] <= pc[1]; px[2] <= px[1];
    slut_a <= {pc[2], p_pen};
    pv[3] <= pv[2]; px[3] <= px[2];
    pv[4] <= pv[3]; px[4] <= px[3];
    lb_wr   <= pv[4] && !px[4][8] && prom_slut_q[3:0] != 4'd0;
    lb_wr_a <= px[4][7:0] ^ {8{crt_flip}};
    lb_wr_d <= prom_slut_q[3:0];
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin obj_a <= {sp_slot, 1'b1}; sp_st <= SP_Y1; end
        SP_Y1: begin obj_a <= {sp_slot, 1'b0}; sp_st <= SP_Y2; end
        SP_Y2: begin
            if (sp_dy[7:4] == 4'd0) begin
                sp_row  <= sp_dy[3:0];
                sp_code <= spb_d;
                sp_st   <= SP_A0;
            end else if (sp_slot == 5'd0)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 5'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin
            sp_nfx  <= spa_d[6];
            sp_c    <= spa_d[3:0];
            sp_x    <= spb_d;
            if (spa_d[7]) sp_row <= ~sp_row;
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
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{crt_flip}};
        sp_sfy  <= sfy;
        sp_buf  <= ~vcnt[0];
        sp_slot <= 5'd23;
        sp_st   <= SP_Y0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Palette index = bank * 32 + lookup value, tiles + 16. Sprites sit over the tilemap.
logic [3:0] lb_hold, s1_spr, s1_tcol;
logic [7:0] pal_a;
logic       hs_d, vs_d, hb_d, vb_d;

assign prom_r_a = pal_a;
assign prom_g_a = pal_a;
assign prom_b_a = pal_a;

always_ff @(posedge clk) begin
    clr_wr <= 1'b0;
    if (ph == 3'd0) begin
        lb_rd_a <= hcnt[7:0];
        clr_a   <= hcnt[7:0];
        rd_sel  <= vcnt[0];
    end
    if (ph == 3'd3) lb_hold <= lb_q;
    if (ph == 3'd3 && !raw_hblank) clr_wr <= 1'b1;

    if (ce_pix) begin
        s1_tcol <= prom_clut_q[3:0];
        s1_spr  <= lb_hold;
        hb_d    <= raw_hblank;
        vb_d    <= raw_vblank;
        hs_d    <= raw_hs;
        vs_d    <= raw_vs;
    end
    if (ph == 3'd0)
        pal_a <= (s1_spr != 4'd0) ? {pal_bank, 1'b0, s1_spr} : {pal_bank, 1'b1, s1_tcol};
end

// 2.2k / 1k / 470 / 220 ohm per gun, 470 ohm load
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

// Both SN76489A straight to the amplifier; a slow DC tracker centres the sum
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

assign pr_i[0] = '0;
assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
