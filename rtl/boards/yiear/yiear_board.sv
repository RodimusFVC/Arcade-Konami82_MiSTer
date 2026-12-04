//  Based on MAME yiear.cpp (Phil Stroffolino, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Yie Ar Kung-Fu board (GX407): MC6809E at 1.536 MHz writing one SN76489A (1.536 MHz) and a VLM5030 (own 3.579545 MHz
// crystal) directly, no sound CPU. 32x32 tilemap of 512 8x8 4bpp chars (no scroll, palette 16-31), 24 16x16 4bpp
// sprites of 512 codes (palette 0-15, pen 0 clear), one 32 x 8 palette PROM, no lookup PROMs.
// IRQ at line 240 and NMI every 32 lines (16, 48 .. 240), each held until its enable in the 4000 latch is cleared.
// Tiles are fetched per pixel; sprites are drawn one line ahead into the sprite line buffers.
// Board flip (4000 bit 0): the tilemap turns on both axes, the sprites mirror vertically only. CRT Flip turns the
// whole picture.
//
// RAM pool: 1 = 5000-57FF (sprite RAM 1 at 5000, sprite RAM 2 at 5400, work RAM; hiscore through port A while paused),
// 2 = 5800-5FFF video RAM, 5 / 6 = sprite line buffers; 0, 3, 4, 7, 8 unused.

module yiear_board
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

    output logic [14:0] rom0_a,     // tiles (16K)
    input  logic  [7:0] rom0_d,
    output logic [15:0] rom2_a,     // main program 8000-FFFF
    input  logic  [7:0] rom2_d,
    output logic [15:0] rom4_a,     // sprites (64K)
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

    output logic signed [15:0] audio
);

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);

assign ce_pix = (div[2:0] == 3'd7);                 // 6.144 MHz
wire   fall_q = (div == 5'd23) & ~pause_x;          // 6809 E = 18.432 MHz / 12 = 1.536 MHz
wire   fall_e = (div == 5'd31) & ~pause_x;
wire   sn_ce  = (div == 5'd31) & ~pause;            // SN76489A, 1.536 MHz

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
wire nmi_line   = vis_start && vcnt[8] && vcnt[4:0] == 5'h10;          // 16V: lines 16, 48 .. 240

// Watchdog: a write to 4F00 kicks it; 128 frames without a kick resets the CPU and the latches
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
logic        irq_ff = 1'b0, nmi_ff = 1'b0;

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
assign cpu_a  = m6809_0_o.a;
assign cpu_do = m6809_0_o.dout;
assign cpu_rw = m6809_0_o.rw;

wire io_bsy  = cpu_a[15:8] == 8'h00;                // 0000 R: VLM5030 BSY on bit 0
wire io_ctl  = cpu_a[15:8] == 8'h40;                // 4000 W: control latch (LS273)
wire io_snl  = cpu_a[15:8] == 8'h48;                // 4800 W: SN76489A data latch
wire io_snw  = cpu_a[15:8] == 8'h49;                // 4900 W: latch -> SN76489A
wire io_vlc  = cpu_a[15:8] == 8'h4A;                // 4A00 W: VLM5030 [1] ST, [2] RST ([0] latch direction)
wire io_vld  = cpu_a[15:8] == 8'h4B;                // 4B00 W: VLM5030 data latch (LS374)
wire io_dsw2 = cpu_a[15:8] == 8'h4C;                // 4C00 R: DSW2
wire io_dsw3 = cpu_a[15:8] == 8'h4D;                // 4D00 R: DSW3
wire io_inp  = cpu_a[15:8] == 8'h4E;                // 4E00 SYSTEM, 4E01 P1, 4E02 P2, 4E03 DSW1
wire io_wd   = cpu_a[15:8] == 8'h4F;                // 4F00 W: watchdog
wire cs_ram  = cpu_a[15:11] == 5'b0101_0;           // 5000-57FF sprite RAM 1 / 2, work RAM
wire cs_vid  = cpu_a[15:11] == 5'b0101_1;           // 5800-5FFF video RAM
wire cs_rom  = cpu_a[15];                           // 8000-FFFF

assign rom2_a = cpu_a;

wire wr = fall_e & ~cpu_rw;

logic [10:0] obj_a;
logic  [7:0] ram_cpu_d, obj_d;
wire         hs_cs = hs_address[15:11] == 5'b0101_0;

wire [10:0] ram_wk_aa = pause ? hs_address[10:0] : cpu_a[10:0];
assign pr_i[1].a_addr = {5'd0, ram_wk_aa};
assign pr_i[1].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[1].a_we   = pause ? hs_cs & hs_write : cs_ram & wr;
assign ram_cpu_d = pr_o[1].a_q;
wire [10:0] ram_wk_ba = obj_a;
assign pr_i[1].b_addr = {5'd0, ram_wk_ba};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign obj_d = pr_o[1].b_q;

assign hs_data_out = ram_cpu_d;

logic [10:0] tile_ram_a;
logic  [7:0] vid_cpu_d, vid_d;

wire [10:0] ram_vid_aa = cpu_a[10:0];
assign pr_i[2].a_addr = {5'd0, ram_vid_aa};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_vid & wr;
assign vid_cpu_d = pr_o[2].a_q;
wire [10:0] ram_vid_ba = tile_ram_a;
assign pr_i[2].b_addr = {5'd0, ram_vid_ba};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign vid_d = pr_o[2].b_q;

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
    else if (cs_ram)  cpu_di = ram_cpu_d;
    else if (cs_vid)  cpu_di = vid_cpu_d;
    else if (io_inp)  cpu_di = inp_d;
    else if (io_dsw2) cpu_di = dsw1;
    else if (io_dsw3) cpu_di = dsw2;
    else if (io_bsy)  cpu_di = {7'd0, vlm_o.bsy};
    else              cpu_di = 8'h00;
end

/////////////////////////////  Control latch, interrupts, sound writes  /////////////////////////////

// 4000: [0] flip screen, [1] NMI enable, [2] IRQ enable (bits 3 / 4: coin counters); cleared at reset
logic [2:0] ctl = 3'd0;
logic [7:0] sn_lat = 8'h00;
logic       sn_wr = 1'b0;
logic [7:0] vlm_lat = 8'h00;
logic [1:0] vlm_ctl = 2'b00;                        // [0] ST, [1] RST

assign wd_kick = io_wd & wr;

always_ff @(posedge clk) begin
    sn_wr <= 1'b0;
    if (cpu_rst) begin
        ctl     <= 3'd0;
        vlm_ctl <= 2'b00;
    end else if (wr) begin
        if (io_ctl) ctl     <= cpu_do[2:0];
        if (io_snl) sn_lat  <= cpu_do;
        if (io_snw) sn_wr   <= 1'b1;
        if (io_vlc) vlm_ctl <= cpu_do[2:1];
        if (io_vld) vlm_lat <= cpu_do;
    end
end

// Both requests are held until the 6809 clears their enable bit
always_ff @(posedge clk) begin
    if (cpu_rst || !ctl[2]) irq_ff <= 1'b0;
    else if (irq_line)      irq_ff <= 1'b1;

    if (cpu_rst || !ctl[1]) nmi_ff <= 1'b0;
    else if (nmi_line)      nmi_ff <= 1'b1;
end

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

wire tflip = ctl[0] ^ crt_flip;                     // tilemap: both axes

/////////////////////////////  Tilemap, fetched per pixel  /////////////////////////////

// Two bytes per tile: [2n] attr ([7] flip x, [6] flip y, [4] code bit 8), [2n+1] code. Char ROM: planes 3 / 2 in
// the first 8K, planes 1 / 0 in the second; a byte holds 4 pixels (bits 7-4 one plane, 3-0 the other).
// Phases of a pixel (div[2:0]): 0 attr address, 1 code address, 3 / 4 char ROM addresses, 6 pen.
wire [2:0] ph = div[2:0];

wire [7:0] lx = hcnt[7:0] ^ {8{tflip}};
wire [7:0] ly = vcnt[7:0] ^ {8{tflip}};

logic [2:0] t_x, t_y;
logic [7:0] t_attr, t_hi;
logic [3:0] t_pen;
logic [13:0] tile_rom_a;

assign rom0_a = {1'b0, tile_rom_a};

wire [2:0] t_fx = t_x ^ {3{t_attr[7]}};
wire [2:0] t_fy = t_y ^ {3{t_attr[6]}};
wire [1:0] t_b  = t_x[1:0];

always_ff @(posedge clk) begin
    case (ph)
        3'd0: begin
            tile_ram_a <= {ly[7:3], lx[7:3], 1'b0};
            t_x <= lx[2:0];
            t_y <= ly[2:0];
        end
        3'd1: tile_ram_a[0] <= 1'b1;
        3'd2: t_attr <= vid_d;
        3'd3: begin
            t_x        <= t_fx;
            tile_rom_a <= {1'b0, t_attr[4], vid_d, t_fx[2], t_fy};
        end
        3'd4: tile_rom_a[13] <= 1'b1;
        3'd5: t_hi <= rom0_d;
        3'd6: t_pen <= {t_hi[3 - t_b], t_hi[7 - t_b], rom0_d[3 - t_b], rom0_d[7 - t_b]};
        default: ;
    endcase
end

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Slot n (0-23): sprite RAM 1 [2n] = attr ([7] flip y, [6] = 0: flip x, [0] code bit 8), [2n+1] = y;
// sprite RAM 2 [2n] = x, [2n+1] = code. Top row = 240 - y (y with the board flip, flip y inverted), one line lower
// for slots 0-18. Sprite ROM: planes 3 / 2 in the first 32K, planes 1 / 0 in the second. Slot 0 is on top.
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

typedef enum logic [2:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [4:0] sp_slot;
logic [7:0] sp_line;
logic       sp_flip;
logic       sp_nfx;                                 // attr [6]: 0 = flip x
logic [8:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;                                   // [4:1] pixel, [0] 0 = first ROM half, 1 = second

wire       sp_low = sp_slot < 5'd19;
wire [7:0] sp_dy  = sp_flip ? sp_line - obj_d - {7'd0, sp_low}
                            : sp_line + obj_d + 8'd16 - {7'd0, sp_low};
wire [3:0] sp_col = sp_nfx ? sp_k[4:1] : ~sp_k[4:1];

logic       pv[3];
logic [1:0] pb[3];
logic [8:0] px[3];
logic [7:0] p_hi;
logic [15:0] spr_rom_a;

assign rom4_a = spr_rom_a;

wire [3:0] p_pen = {p_hi[3 - pb[2]], p_hi[7 - pb[2]], rom4_d[3 - pb[2]], rom4_d[7 - pb[2]]};

always_ff @(posedge clk) begin
    pv[0] <= sp_st == SP_PIX && !sp_k[0];
    pb[0] <= sp_col[1:0];
    px[0] <= {1'b0, sp_x} + {5'd0, sp_k[4:1]};
    spr_rom_a <= {sp_k[0], sp_code, sp_row[3], sp_col[3:2], sp_row[2:0]};
    pv[1] <= pv[0]; pb[1] <= pb[0]; px[1] <= px[0];
    if (pv[1]) p_hi <= rom4_d;
    pv[2] <= pv[1]; pb[2] <= pb[1]; px[2] <= px[1];
    lb_wr   <= pv[2] && !px[2][8] && p_pen != 4'd0;
    lb_wr_a <= px[2][7:0] ^ {8{crt_flip}};
    lb_wr_d <= p_pen;
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin obj_a <= {1'b0, 4'd0, sp_slot, 1'b1}; sp_st <= SP_Y1; end        // y
        SP_Y1: begin obj_a <= {1'b1, 4'd0, sp_slot, 1'b1}; sp_st <= SP_Y2; end        // code
        SP_Y2: begin
            if (sp_dy[7:4] == 4'd0) begin
                sp_row <= sp_dy[3:0];
                obj_a  <= {1'b0, 4'd0, sp_slot, 1'b0};                                  // attr
                sp_st  <= SP_A0;
            end else if (sp_slot == 5'd0)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 5'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin
            sp_code[7:0] <= obj_d;
            obj_a <= {1'b1, 4'd0, sp_slot, 1'b0};                                       // x
            sp_st <= SP_A1;
        end
        SP_A1: begin
            sp_code[8] <= obj_d[0];
            sp_nfx     <= obj_d[6];
            if (obj_d[7] ^ sp_flip) sp_row <= ~sp_row;
            sp_st <= SP_A2;
        end
        SP_A2: begin
            sp_x  <= obj_d;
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
        sp_flip <= ctl[0];
        sp_buf  <= ~vcnt[0];
        sp_slot <= 5'd23;
        sp_st   <= SP_Y0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Sprites (palette 0-15) sit over the tilemap (palette 16-31)
logic [3:0] lb_hold, s1_spr, s1_tpen;
logic [4:0] pal_a;
logic       hs_d, vs_d, hb_d, vb_d;

assign prom_pal_a = pal_a;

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
        s1_tpen <= t_pen;
        s1_spr  <= lb_hold;
        hb_d    <= raw_hblank;
        vb_d    <= raw_vblank;
        hs_d    <= raw_hs;
        vs_d    <= raw_vs;
    end
    if (ph == 3'd0)
        pal_a <= (s1_spr != 4'd0) ? {1'b0, s1_spr} : {1'b1, s1_tpen};
end

// PROM [2:0] red, [5:3] green (1k / 470 / 220 ohm), [7:6] blue (470 / 220 ohm)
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

// SN76489A and VLM5030 summed at equal gain into the amplifier (a full-scale VLM sample = four full-scale SN
// channels); a slow DC tracker centres the sum
logic [7:0] fdiv = 8'd0;
always_ff @(posedge clk) fdiv <= fdiv + 8'd1;

wire signed [10:0] sn_snd  = sn76489_o.sound;
wire signed [9:0]  vlm_snd = vlm_o.audio;
wire signed [31:0] mix     = (32'(sn_snd) <<< 4) + (32'(vlm_snd) <<< 6);
wire signed [47:0] mix_f   = 48'(mix) <<< 16;          // tracker keeps 16 fractional bits, so it settles to zero
logic signed [47:0] dc = 48'sd0;
always_ff @(posedge clk) if (fdiv == 8'd0) dc <= dc + ((mix_f - dc) >>> 12);

wire signed [31:0] ac = mix - 32'((dc + 48'sd32768) >>> 16);   // rounded: the settled residue gives exactly 0
assign audio = ac > 32'sd32767 ? 16'sd32767 : ac < -32'sd32768 ? -16'sd32768 : ac[15:0];

assign pr_i[0] = '0;
assign pr_i[3] = '0;
assign pr_i[4] = '0;
assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
