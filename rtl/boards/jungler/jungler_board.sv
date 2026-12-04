//  Based on MAME rallyx.cpp, rallyx_v.cpp (Nicola Salmoria, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Jungler / Tactician / Loco-Motion board: Z80 main CPU (3.072 MHz) on a Rally-X style video board; the sound board
// (Z80 + 2 AY, Loco-Motion memory map) is the core's Time Pilot sound board, fed through snd_latch / snd_irq / snd_mute.
// game: 0 Jungler, 1 Tactician, 2 Loco-Motion / Guttang Gottong (Tactician and Loco-Motion use the 9-bit tile code,
// tile-over-sprite priority and their own sprite / bullet decode; Loco-Motion shows 256 columns instead of 288).
// 288 x 224 raster (256 x 224 on Loco-Motion), 384 x 264 at 6.144 MHz. Video RAM 8000-8FFF: playfield 32 x 32 (code
// 8400, attribute 8C00, X / Y scroll), radar / score panel 8 x 32 (code 8000, attribute 8800) shown in the 64 columns
// right of x 224, 6 sprites (16 x 16) and 12 bullets (4 x 4 shapes from the dots PROM, radar attribute RAM A000-A00F).
// Bullets take the second palette bank at reduced level; a bullet over a sprite changes the sprite pixel instead
// (colour groups 0-3 -> 4-7, groups 4-7 unchanged, others at reduced level). Optional starfield (latch Q7): 17-bit
// LFSR stepped over 288 x 256 positions per frame, a star where the pixel's colour index is 0.
// Board flip (latch Q3) mirrors the tilemaps (W - 1 - x, 255 - y), moves the panel to the left and mirrors the
// starfield (255 - x, 255 - y); sprite and bullet positions are not mirrored. CRT flip turns the whole picture.
// Every pixel is fetched in its own 8-clock slot one pixel ahead (video RAM -> tile ROM -> lookup PROM -> palette PROM);
// sprites and bullets of the next line go into line buffers during the current line.
//
// RAM pool:
//   block 0  video RAM 8000-8FFF              A: CPU / hiscore    B: pixel fetch (slots 0-1), sprite engine (2-7)
//   block 1  work RAM 9800-9FFF               A: CPU / hiscore    B: unused
//   block 2  sprite line buffer, pen          A: sprite engine    B: display read
//   block 3  sprite line buffer {2+, valid}   A: sprite engine    B: display read + clear
//   block 4  bullet line buffer {on, pixel}   A: sprite engine    B: display read + clear
//   block 5  radar attribute RAM A000-A00F    A: CPU write        B: sprite engine
//   blocks 6, 7 unused; block 8 belongs to the sound board

module jungler_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    input  logic  [1:0] game,           // 0 Jungler, 1 Tactician, 2 Loco-Motion
    output logic        ce_pix,

    input  logic  [7:0] in0,            // P1
    input  logic  [7:0] in1,            // P2
    input  logic  [7:0] in2,            // DSW1 (sound board switches)
    input  logic  [7:0] dsw0,           // DSW2 (CPU board switches)
    input  logic  [7:0] dsw1,
    input  logic  [7:0] dsw2,

    output logic [14:0] rom0_a,         // Z80 program 0000-7FFF
    input  logic  [7:0] rom0_d,
    output logic [13:0] rom1_a,         // gfx1, tile stream
    input  logic  [7:0] rom1_d,
    output logic [13:0] rom1b_a,        // gfx1, sprite stream
    input  logic  [7:0] rom1b_d,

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

    output logic        wd_reset,
    output logic  [7:0] snd_latch,
    output logic        snd_irq,
    output logic        snd_mute,

    output chip_pool_pkg::z80r_i_t     z80_0_i,
    input  chip_pool_pkg::z80r_o_t     z80_0_o,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic  [4:0] prom_pal_a,     // palette PROM (32 x 8)
    input  logic  [7:0] prom_pal_q,
    output logic  [7:0] prom_lut_a,     // colour lookup PROM (256 x 4)
    input  logic  [7:0] prom_lut_q,
    output logic  [7:0] prom_dot_a,     // bullet dots PROM (gfx2)
    input  logic  [7:0] prom_dot_q
);

wire loco   = game != 2'd0;             // Tactician / Loco-Motion tile, sprite and bullet decode, tile priority
wire narrow = game == 2'd2;             // 256 visible columns

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [3:0] div = 4'd0;
always_ff @(posedge clk) div <= div + 4'd1;

wire [2:0] ph = div[2:0];                           // pixel slot phase; the counters move at phase 7
assign ce_pix = (ph == 3'd7);                       // 6.144 MHz
wire   cpu_ce = (div == 4'd15) & ~pause;            // Z80 3.072 MHz

// 384 x 264: hcnt 128-511, vcnt 248-511; vcnt 256-511 = screen y 0-255 (visible 16-239);
// screen x 0-287 = hcnt 224-511 (Loco-Motion: x 0-255 = hcnt 256-511)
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

wire [8:0] act_start = narrow ? 9'd256 : 9'd224;
wire [8:0] wmax      = narrow ? 9'd255 : 9'd287;    // last visible column

wire [8:0] v_line = vcnt - 9'd248;
wire [8:0] hs_on  = (narrow ? 9'd176 : 9'd160) + {{4{h_adj[3]}}, h_adj, 1'b0};
wire [8:0] vs_on  = v_adj[3] ? 9'd268 + {{5{1'b1}}, v_adj} : 9'd4 + {5'd0, v_adj};
wire [8:0] vs_beg = (vs_on >= 9'd264) ? vs_on - 9'd264 : vs_on;
wire [9:0] vs_dist = (v_line >= vs_beg) ? {1'b0, v_line - vs_beg} : {1'b0, v_line} + 10'd264 - {1'b0, vs_beg};

wire raw_hblank = hcnt < act_start;
wire raw_vblank = (vcnt < 9'd272) || (vcnt >= 9'd496);
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

wire line_start   = ce_pix && hcnt == 9'd128;
wire vblank_start = ce_pix && hcnt == act_start - 9'd1 && vcnt == 9'd496;   // next pixel opens screen line 240

// Watchdog: A080 write kicks it; about 3 s (182 frames) without a kick resets the board CPUs (and the sound board)
logic       wd_vb = 1'b0, wd_kick;
logic [7:0] wd_cnt = 8'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                                wd_cnt <= 8'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)   wd_cnt <= (wd_cnt == 8'd182) ? 8'd0 : wd_cnt + 8'd1;
end
wire wd_rst  = wd_cnt == 8'd182;
wire cpu_rst = reset | wd_rst;
assign wd_reset = wd_rst;

/////////////////////////////  Z80  /////////////////////////////

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di;
logic        cpu_mreq_n, cpu_wr_n, cpu_rfsh_n;
logic        nmi_ff = 1'b0;

assign z80_0_i.reset_n = ~cpu_rst;
assign z80_0_i.ce      = cpu_ce;
assign z80_0_i.wait_n  = 1'b1;
assign z80_0_i.int_n   = 1'b1;
assign z80_0_i.nmi_n   = ~nmi_ff;
assign z80_0_i.di      = cpu_di;
assign cpu_a      = z80_0_o.a;
assign cpu_do     = z80_0_o.dout;
assign cpu_mreq_n = z80_0_o.mreq_n;
assign cpu_wr_n   = z80_0_o.wr_n;
assign cpu_rfsh_n = z80_0_o.rfsh_n;

wire mem     = ~cpu_mreq_n & cpu_rfsh_n;
wire cs_rom  = mem && !cpu_a[15];                           // 0000-7FFF
wire cs_vram = mem && cpu_a[15:12] == 4'h8;                 // 8000-8FFF video RAM
wire cs_wram = mem && cpu_a[15:11] == 5'b1001_1;            // 9800-9FFF work RAM
wire cs_io   = mem && cpu_a[15:9]  == 7'b1010_000;          // A000-A1FF

assign rom0_a = cpu_a[14:0];

wire wr_strobe = mem & ~cpu_wr_n & ~pause;
logic wr_d = 1'b0;
always_ff @(posedge clk) wr_d <= wr_strobe;
wire wr_edge = wr_strobe & ~wr_d;

// Hiscore: through the CPU side of blocks 0 / 1 while the CPU is paused
wire hs_vram = hs_address[15:12] == 4'h8;
wire hs_wram = hs_address[15:11] == 5'b1001_1;

logic [11:0] vram_b_a;
logic  [7:0] vram_cpu_d, wram_cpu_d, vram_d;

assign pr_i[0].a_addr = {4'd0, pause ? hs_address[11:0] : cpu_a[11:0]};
assign pr_i[0].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[0].a_we   = pause ? hs_vram & hs_write : cs_vram & wr_strobe;
assign vram_cpu_d     = pr_o[0].a_q;
assign pr_i[0].b_addr = {4'd0, vram_b_a};
assign pr_i[0].b_d    = 8'd0;
assign pr_i[0].b_we   = 1'b0;
assign vram_d         = pr_o[0].b_q;

assign pr_i[1].a_addr = {5'd0, pause ? hs_address[10:0] : cpu_a[10:0]};
assign pr_i[1].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[1].a_we   = pause ? hs_wram & hs_write : cs_wram & wr_strobe;
assign wram_cpu_d     = pr_o[1].a_q;
assign pr_i[1].b_addr = 16'd0;
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;

assign hs_data_out = hs_vram ? vram_cpu_d : wram_cpu_d;

// Radar attribute RAM: writes to A000-A0FF (A080 is the watchdog), low nibble; read by the bullet engine
logic [3:0] rat_a;
wire cs_rat = cs_io && cpu_a[8] == 1'b0 && cpu_a[7:0] != 8'h80;
assign pr_i[5].a_addr = {12'd0, cpu_a[3:0]};
assign pr_i[5].a_d    = {4'd0, cpu_do[3:0]};
assign pr_i[5].a_we   = cs_rat & wr_strobe;
assign pr_i[5].b_addr = {12'd0, rat_a};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = 1'b0;
wire [3:0] rat_q = pr_o[5].b_q[3:0];

// A000 P1, A080 P2, A100 DSW1, A180 DSW2
logic [7:0] io_d;
always_comb begin
    case (cpu_a[8:7])
        2'd0: io_d = in0;
        2'd1: io_d = in1;
        2'd2: io_d = in2;
        2'd3: io_d = dsw0;
    endcase
end

always_comb begin
    if      (cs_rom)  cpu_di = rom0_d;
    else if (cs_vram) cpu_di = vram_cpu_d;
    else if (cs_wram) cpu_di = wram_cpu_d;
    else if (cs_io)   cpu_di = io_d;
    else              cpu_di = 8'hFF;
end

// A080 watchdog, A100 sound command, A130 / A140 playfield X / Y scroll, A180-A187 latch (D0):
// Q0 sound IRQ trigger, Q1 NMI enable / acknowledge, Q2 sound mute, Q3 flip, Q4 / Q6 coin counters, Q7 stars
logic [7:0] mainlatch = 8'h00;
logic [7:0] scroll_x = 8'h00, scroll_y = 8'h00;
logic [7:0] snd_cmd = 8'h00;

wire io_wr = cs_io && wr_edge;
assign wd_kick = io_wr && cpu_a[8:0] == 9'h080;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        mainlatch <= 8'h00;
        snd_cmd   <= 8'h00;
        scroll_x  <= 8'h00;
        scroll_y  <= 8'h00;
    end else if (io_wr) begin
        if (cpu_a[8:0] == 9'h100)       snd_cmd  <= cpu_do;
        if (cpu_a[8:0] == 9'h130)       scroll_x <= cpu_do;
        if (cpu_a[8:0] == 9'h140)       scroll_y <= cpu_do;
        if (cpu_a[8:3] == 6'b1_1000_0)  mainlatch[cpu_a[2:0]] <= cpu_do[0];
    end
end

assign snd_latch = snd_cmd;
assign snd_irq   = mainlatch[0];
assign snd_mute  = mainlatch[2];
wire   gflip     = mainlatch[3];
wire   stars_en  = mainlatch[7];

// NMI at vblank while Q1 is set; Q1 low clears it
always_ff @(posedge clk) begin
    if (cpu_rst || !mainlatch[1]) nmi_ff <= 1'b0;
    else if (vblank_start)        nmi_ff <= 1'b1;
end

/////////////////////////////  Pixel fetch (one pixel ahead)  /////////////////////////////

// Fetched pixel: screen column xn of this line. mx = picture column after CRT flip; tx / ty = tilemap coordinates
// after both flips. Panel (fg) = picture x >= 224, or x < 64 (32 on Loco-Motion) when the board is flipped.
wire [9:0] xn10  = {1'b0, hcnt} + 10'd1 - {1'b0, act_start};
wire       f_on  = !xn10[9] && xn10[8:0] <= wmax;
wire [8:0] xn    = xn10[8:0];
wire [7:0] sy    = vcnt[7:0];
wire       mflip = gflip ^ crt_flip;
wire [8:0] mx    = crt_flip ? wmax - xn : xn;
wire [8:0] tx    = mflip ? wmax - xn : xn;
wire [7:0] ty    = mflip ? ~sy : sy;
wire       in_fg = gflip ? (mx < (narrow ? 9'd32 : 9'd64)) : (mx >= 9'd224);
wire [7:0] lx    = tx[7:0] + scroll_x;
wire [7:0] ly    = ty + scroll_y;
wire [2:0] f_px  = in_fg ? tx[2:0] : lx[2:0];
wire [2:0] f_py  = in_fg ? ty[2:0] : ly[2:0];
wire [11:0] code_a = in_fg ? {2'b00, ty[7:3], 2'b00, tx[5:3]} : {2'b01, ly[7:3], lx[7:3]};

logic [11:0] eng_va;                                // sprite engine video RAM address (slots 2-7)
assign vram_b_a = (ph == 3'd0) ? code_a : (ph == 3'd1) ? (code_a | 12'h800) : eng_va;

// line buffer index of the fetched pixel (picture x), display half = this line's parity
wire       rd_buf = vcnt[0];
wire [10:0] lb_ra = {rd_buf, 1'b0, mx};

logic  [7:0] t_code;
logic  [2:0] t_px, t_py;
logic  [5:0] t_col;
logic        t_cat, t_on;
logic [13:0] t_rom_a;
logic  [1:0] t_j;
logic  [7:0] t_lut_a, s_lut_a;
logic  [7:0] s_pen;
logic        s_on, s_two, b_on;
logic  [1:0] b_pix;
logic  [3:0] s_ind;
logic        p_star;
logic  [5:0] p_starc;
logic        o_on;

wire       a_fx  = loco ? vram_d[7] : ~vram_d[6];
wire       a_fy  = vram_d[7];
wire [2:0] a_px  = t_px ^ {3{a_fx}};
wire [2:0] a_py  = t_py ^ {3{a_fy}};
wire [8:0] a_cod = loco ? {t_code[7], vram_d[6], t_code[6:0]} : {1'b0, t_code};

assign rom1_a = t_rom_a;

always_ff @(posedge clk) begin
    case (ph)
        3'd1: begin                                 // tile code; line buffers
            t_code  <= vram_d;
            t_px    <= f_px;
            t_py    <= f_py;
            t_on    <= f_on;
            s_pen   <= pr_o[2].b_q;
            s_on    <= pr_o[3].b_q[0];
            s_two   <= pr_o[3].b_q[1];
            b_on    <= pr_o[4].b_q[2];
            b_pix   <= pr_o[4].b_q[1:0];
            // a bullet over a sprite of colour group 0-3 shows group 4-7
            s_lut_a <= (pr_o[4].b_q[2] && pr_o[2].b_q[7:4] == 4'd0) ? (pr_o[2].b_q | 8'h10) : pr_o[2].b_q;
        end
        3'd2: begin                                 // attribute -> tile ROM address
            t_rom_a <= {1'b0, a_cod, ~a_px[2], a_py};
            t_j     <= a_px[1:0];
            t_col   <= vram_d[5:0];
            t_cat   <= vram_d[5];
        end
        3'd3: s_ind <= prom_lut_q[3:0];             // sprite pixel colour
        3'd4: t_lut_a <= {t_col, rom1_d[3 - t_j], rom1_d[7 - t_j]};
        default: ;
    endcase
end

/////////////////////////////  Starfield  /////////////////////////////

// 17-bit LFSR, one step per position of a 288 x 256 grid (screen order); a star where bit 16 = 0, bits 7:1 = 1 and
// colour ~[13:8] != 0, shown on positions with (y ^ x / 8) odd. Board flip reads the grid at (255 - x, 255 - y), CRT
// flip at (W - 1 - x, 255 - y): with one flip the LFSR runs backwards from the last grid position used.
logic [16:0] st = 17'h00001;
logic  [8:0] g_col = 9'd288;
logic        g_line = 1'b0;
logic  [5:0] g_hold = 6'd0;
wire         g_act = g_line && g_col != 9'd288;
wire  [16:0] st_fwd = {st[15:0], ~st[16] ^ st[4]};
wire  [16:0] st_bwd = {~(st[0] ^ st[5]), st[16:1]};

always_ff @(posedge clk) begin
    if (ce_pix) begin
        if (hcnt == act_start - 9'd2) begin
            g_col  <= 9'd0;
            g_line <= vcnt[8];
        end else if (g_col != 9'd288)
            g_col <= g_col + 9'd1;

        if (line_start && vcnt == 9'd250) begin
            st     <= mflip ? ((crt_flip && !narrow) ? 17'h120FF : 17'h17321) : 17'h00001;
            g_hold <= (gflip && crt_flip && !narrow) ? 6'd32 : 6'd0;
        end else if (g_act) begin
            if (g_hold != 6'd0) g_hold <= g_hold - 6'd1;
            else                st     <= mflip ? st_bwd : st_fwd;
        end
    end
end

// grid position of the fetched pixel
wire [9:0] gx = !mflip ? ((crt_flip && !narrow) ? {1'b0, xn} - 10'd32 : {1'b0, xn}) :
                         (crt_flip ? {1'b0, wmax - xn} : 10'd255 - {1'b0, xn});
wire [7:0] gy = mflip ? ~sy : sy;
wire       g_ok = !gx[9] && gx[8:0] <= wmax && !(gflip && gx[8]) && (gy[0] ^ gx[3]);
wire       star_here = stars_en && g_ok && !st[16] && st[7:1] == 7'h7F && st[13:8] != 6'h3F;

/////////////////////////////  Compose, palette, output  /////////////////////////////

logic [4:0] pal_a;
logic       p_dim;
assign prom_pal_a = pal_a;

// a high-priority tile (Tactician / Loco-Motion, attribute [5]) hides a sprite pixel unless another sprite pixel
// was drawn there before it
wire       sp_vis = s_on && !(loco && t_cat && !s_two);
wire [3:0] t_ind  = prom_lut_q[3:0];

always_ff @(posedge clk) begin
    if (ph == 3'd6) begin
        o_on    <= t_on;
        if (sp_vis) begin
            pal_a <= {1'b0, s_ind};
            p_dim <= b_on && s_pen[7:5] != 3'd0;
        end else if (b_on) begin
            pal_a <= {3'b100, b_pix};
            p_dim <= 1'b1;
        end else begin
            pal_a <= {1'b0, t_ind};
            p_dim <= 1'b0;
        end
        p_star  <= star_here && !(sp_vis ? s_ind != 4'd0 : (b_on || t_ind != 4'd0));
        p_starc <= ~st[13:8];
    end
end

// Palette PROM: [2:0] red (1k, 470, 220), [5:3] green (same), [7:6] blue (470, 220), 1k pull-downs, scaled to the
// star ladder (150 / 100 ohm per channel); bullets and covered sprite pixels at 0.6 of that level
function automatic [7:0] lv_rg(input [2:0] b, input d);
    case ({d, b})
        4'h0: lv_rg = 8'd0;   4'h1: lv_rg = 8'd29;  4'h2: lv_rg = 8'd63;  4'h3: lv_rg = 8'd92;
        4'h4: lv_rg = 8'd134; 4'h5: lv_rg = 8'd163; 4'h6: lv_rg = 8'd196; 4'h7: lv_rg = 8'd226;
        4'h8: lv_rg = 8'd0;   4'h9: lv_rg = 8'd17;  4'hA: lv_rg = 8'd37;  4'hB: lv_rg = 8'd55;
        4'hC: lv_rg = 8'd80;  4'hD: lv_rg = 8'd97;  4'hE: lv_rg = 8'd117; 4'hF: lv_rg = 8'd135;
    endcase
endfunction

function automatic [7:0] lv_b(input [1:0] b, input d);
    case ({d, b})
        3'd0: lv_b = 8'd0;  3'd1: lv_b = 8'd71;  3'd2: lv_b = 8'd151; 3'd3: lv_b = 8'd222;
        3'd4: lv_b = 8'd0;  3'd5: lv_b = 8'd42;  3'd6: lv_b = 8'd90;  3'd7: lv_b = 8'd133;
    endcase
endfunction

function automatic [7:0] lv_st(input [1:0] b);
    case (b)
        2'd0: lv_st = 8'd0;  2'd1: lv_st = 8'd102;  2'd2: lv_st = 8'd153;  2'd3: lv_st = 8'd255;
    endcase
endfunction

logic [7:0] c_r, c_g, c_b;
logic       c_on, c_star, c_dim;
logic [5:0] c_starc;
always_ff @(posedge clk) begin
    if (ph == 3'd7) begin
        c_on    <= o_on;
        c_star  <= p_star;
        c_starc <= p_starc;
        c_dim   <= p_dim;
    end
    if (ph == 3'd0) begin                           // palette PROM data of the pixel composed one slot earlier
        if (!c_on) begin
            c_r <= 8'd0; c_g <= 8'd0; c_b <= 8'd0;
        end else if (c_star) begin
            c_r <= lv_st(c_starc[1:0]); c_g <= lv_st(c_starc[3:2]); c_b <= lv_st(c_starc[5:4]);
        end else begin
            c_r <= lv_rg(prom_pal_q[2:0], c_dim); c_g <= lv_rg(prom_pal_q[5:3], c_dim); c_b <= lv_b(prom_pal_q[7:6], c_dim);
        end
    end
end

always_ff @(posedge clk) begin
    if (ce_pix) begin
        video_hblank <= raw_hblank;
        video_vblank <= raw_vblank;
        video_hs     <= raw_hs;
        video_vs     <= raw_vs;
        if (raw_hblank | raw_vblank) begin
            video_r <= 8'd0;
            video_g <= 8'd0;
            video_b <= 8'd0;
        end else begin
            video_r <= c_r;
            video_g <= c_g;
            video_b <= c_b;
        end
    end
end

/////////////////////////////  Sprites and bullets: next line into the line buffers  /////////////////////////////

// One engine step per pixel slot (phase 5): video RAM data of the address set one step earlier, tile ROM data and
// dots PROM data of the address set one step earlier. Sprites 0x1E down to 0x14 (the later one on top), then bullets
// 0x14-0x1F. Sprite: A = 8000 + n (code / flip), B = 8001 + n (x), C = 8800 + n (y = 241 - C), D = 8801 + n
// ([7] x bit 8, [5:0] colour); a pixel is written where its lookup colour is not 0. Bullet: x = 8020 + n plus 256 when
// radar attribute [3] is 0, y = 253 - 8820 + n (252 on Tactician / Loco-Motion), shape = attribute [2:0] ^ 7.
typedef enum logic [3:0] { E_IDLE, E_SC, E_SA, E_SB, E_SD, E_SPIX, E_BY, E_BX, E_BPIX } e_state_t;
e_state_t   e_st = E_IDLE;
wire        estep = ph == 3'd5;
logic [7:0] e_line;
logic       e_buf;
logic [2:0] e_si;                                   // sprite 0-5 = offset 0x1E - 2 e_si
logic [3:0] e_bi;                                   // bullet 0-11 = offset 0x14 + e_bi
logic [3:0] e_px, e_row;
logic [6:0] e_code;
logic       e_fx, e_fy;
logic [5:0] e_col;
logic [7:0] e_xlo;
logic [8:0] e_x;
logic [1:0] e_brow;
logic [2:0] e_shape;
logic [7:0] e_lut_a;
logic [8:0] e_wx;
logic       e_pend = 1'b0;
logic [13:0] e_rom_a;
logic [7:0] e_dot_a;

wire [4:0] s_offs = 5'h1E - {1'b0, e_si, 1'b0};
wire [4:0] b_offs = 5'h14 + {1'b0, e_bi};
wire [4:0] s_offs_n = 5'h1C - {1'b0, e_si, 1'b0};  // next sprite
wire [4:0] b_offs_n = 5'h15 + {1'b0, e_bi};        // next bullet
wire [9:0] e_dy  = {2'b00, e_line} + {2'b00, vram_d} - 10'd241;
wire [9:0] e_by  = {2'b00, e_line} + {2'b00, vram_d} - (loco ? 10'd252 : 10'd253);

// tile ROM address of sprite pixel p (after flip): 64 bytes per sprite, x groups at bytes 8, 0, 24, 16, rows 8-15 at +32
function automatic [13:0] spr_a(input [6:0] code, input [3:0] row, input [3:0] p, input fx, input fy);
    logic [3:0] fp, fr;
    fp = p ^ {4{fx}};
    fr = row ^ {4{fy}};
    spr_a = {1'b0, code, fr[3], fp[3], ~fp[2], fr[2:0]};
endfunction

wire [3:0] e_fp = e_px ^ {4{e_fx}};
wire [1:0] e_j  = e_fp[1:0];
wire [9:0] e_sx = {1'b0, e_x} + {6'd0, e_px};
wire [9:0] e_bx = {1'b0, e_x} + {8'd0, e_px[1:0]};

logic [11:0] e_va = 12'd0;
assign eng_va     = e_va;
assign rom1b_a    = e_rom_a;
assign prom_dot_a = e_dot_a;
assign rat_a      = b_offs[3:0];
always_ff @(posedge clk) begin
    if (estep) begin
        case (e_st)
            E_IDLE: ;
            E_SC: begin
                if (e_dy[9:4] == 6'd0) begin
                    e_row <= e_dy[3:0];
                    e_va  <= {7'd0, s_offs};                    // A
                    e_st  <= E_SA;
                end else if (e_si == 3'd5) begin
                    e_bi <= 4'd0;
                    e_va <= 12'h834;                            // radar y of bullet 0x14
                    e_st <= E_BY;
                end else begin
                    e_si <= e_si + 3'd1;
                    e_va <= {7'b1000_000, s_offs_n};            // C of the next sprite
                end
            end
            E_SA: begin
                if (loco) begin
                    e_code <= {vram_d[7], vram_d[0], vram_d[6:2]};
                    e_fx   <= vram_d[1];
                    e_fy   <= vram_d[1];
                end else begin
                    e_code <= {1'b0, vram_d[7:2]};
                    e_fx   <= vram_d[0];
                    e_fy   <= vram_d[1];
                end
                e_va <= {7'd0, s_offs + 5'd1};                  // B
                e_st <= E_SB;
            end
            E_SB: begin
                e_xlo <= vram_d;
                e_va  <= {7'b1000_000, s_offs + 5'd1};          // D
                e_st  <= E_SD;
            end
            E_SD: begin
                e_x     <= {vram_d[7], e_xlo};
                e_col   <= vram_d[5:0];
                e_px    <= 4'd0;
                e_rom_a <= spr_a(e_code, e_row, 4'd0, e_fx, e_fy);
                e_st    <= E_SPIX;
            end
            E_SPIX: begin
                e_lut_a <= {e_col, rom1b_d[3 - e_j], rom1b_d[7 - e_j]};
                e_wx    <= e_sx[8:0];
                e_px    <= e_px + 4'd1;
                e_rom_a <= spr_a(e_code, e_row, e_px + 4'd1, e_fx, e_fy);
                if (e_px == 4'd15) begin
                    if (e_si == 3'd5) begin
                        e_bi <= 4'd0;
                        e_va <= 12'h834;
                        e_st <= E_BY;
                    end else begin
                        e_si <= e_si + 3'd1;
                        e_va <= {7'b1000_000, s_offs_n};
                        e_st <= E_SC;
                    end
                end
            end
            E_BY: begin
                if (e_by[9:2] == 8'd0) begin
                    e_brow <= e_by[1:0];
                    e_va   <= {7'b0000_001, b_offs};            // radar x (8020 + n)
                    e_st   <= E_BX;
                end else if (e_bi == 4'd11)
                    e_st <= E_IDLE;
                else begin
                    e_bi <= e_bi + 4'd1;
                    e_va <= {7'b1000_001, b_offs_n};            // radar y of the next bullet
                end
            end
            E_BX: begin
                e_x     <= {~rat_q[3], vram_d};
                e_shape <= rat_q[2:0] ^ 3'd7;
                e_px    <= 4'd0;
                e_dot_a <= {1'b0, rat_q[2:0] ^ 3'd7, e_brow, 2'd0};
                e_st    <= E_BPIX;
            end
            E_BPIX: begin
                e_px    <= e_px + 4'd1;
                e_dot_a <= {1'b0, e_shape, e_brow, e_px[1:0] + 2'd1};
                if (e_px[1:0] == 2'd3) begin
                    if (e_bi == 4'd11)
                        e_st <= E_IDLE;
                    else begin
                        e_bi <= e_bi + 4'd1;
                        e_va <= {7'b1000_001, b_offs_n};
                        e_st <= E_BY;
                    end
                end
            end
            default: e_st <= E_IDLE;
        endcase
    end

    if (line_start) begin
        e_line <= crt_flip ? ~(vcnt[7:0] + 8'd1) : vcnt[7:0] + 8'd1;
        e_buf  <= ~vcnt[0];
        e_si   <= 3'd0;
        e_va   <= 12'h81E;                                  // C of sprite 0x1E
        e_st   <= E_SC;
    end
end

// Sprite pixel: lookup at slot 7, line buffer write at slot 1 (block 3 keeps whether a pixel was already there)
logic        lbw = 1'b0;
wire  [10:0] lbw_a = {e_buf, 1'b0, e_wx};
wire   [7:0] lbw_d = e_lut_a;
always_ff @(posedge clk) begin
    if (estep) e_pend <= e_st == E_SPIX && e_sx <= {1'b0, wmax};
    lbw <= ph == 3'd0 && e_pend && prom_lut_q[3:0] != 4'd0;
end

// Bullet pixel: written in the slot after its step (pixel 3 of the dots is transparent)
logic        bw = 1'b0;
logic [10:0] bw_a;
logic  [1:0] bw_d;
always_ff @(posedge clk) begin
    bw   <= estep && e_st == E_BPIX && prom_dot_q[1:0] != 2'd3 && e_bx <= {1'b0, wmax};
    bw_a <= {e_buf, 1'b0, e_bx[8:0]};
    bw_d <= prom_dot_q[1:0];
end

assign prom_lut_a = (ph == 3'd2) ? s_lut_a : (ph == 3'd5) ? t_lut_a : e_lut_a;

wire lb_clr = ph == 3'd3 && f_on;

assign pr_i[2].a_addr = {5'd0, lbw_a};
assign pr_i[2].a_d    = lbw_d;
assign pr_i[2].a_we   = lbw;
assign pr_i[2].b_addr = {5'd0, lb_ra};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;

assign pr_i[3].a_addr = {5'd0, lbw_a};
assign pr_i[3].a_d    = {6'd0, pr_o[3].a_q[0], 1'b1};
assign pr_i[3].a_we   = lbw;
assign pr_i[3].b_addr = {5'd0, lb_ra};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = lb_clr;

assign pr_i[4].a_addr = {5'd0, bw_a};
assign pr_i[4].a_d    = {5'd0, 1'b1, bw_d};
assign pr_i[4].a_we   = bw;
assign pr_i[4].b_addr = {5'd0, lb_ra};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = lb_clr;

assign pr_i[6] = '0;
assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
