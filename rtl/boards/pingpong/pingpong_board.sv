//  Based on MAME pingpong.cpp (Jarek Parchanski, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

// Konami's Ping-Pong board: Z80, SN76489A, 32x32 2bpp tilemap (no scroll), 20 sprites of 16x16 2bpp.
// Raster 6.144 MHz, 384 x 264, 256 x 224 shown. Interrupts per scanline: IRQ on line 240, NMI on every line that is a
// multiple of 32 (0, 32 .. 224, 256), each behind its A000 enable bit. The tilemap row for the next line is drawn into
// a line buffer (rpool 7), the sprites into the sprite line buffers (rpool 5 / 6); sprites sit over every tile pixel.
// Sprites are kept to lines 32-231. Flip (CRT flip only) = both screen axes inverted.
//
// RAM pool map:
//   rpool 1  video RAM 8400-87FF    A: Z80 (hiscore while paused)  B: tile fetch
//   rpool 2  colour RAM 8000-83FF   A: Z80                         B: tile fetch
//   rpool 3  RAM 9000-97FF          A: Z80 (hiscore while paused)  B: sprite fetch (sprite RAM 9003-9052)
//   rpool 5 / 6  sprite line buffers, rpool 7  tile line buffer (two halves); rpool 0, 4, 8 unused

module pingpong_board
(
    input  logic        clk,            // 49.152 MHz
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [7:0] in0,            // SYSTEM
    input  logic  [7:0] in1,            // INPUTS
    input  logic  [7:0] in2,
    input  logic  [7:0] dsw0,           // DSW1
    input  logic  [7:0] dsw1,           // DSW2
    input  logic  [7:0] dsw2,

    output logic [14:0] rom0_a,     // sprites
    input  logic  [7:0] rom0_d,
    output logic [13:0] rom1_a,     // tiles
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,     // Z80 program 0000-7FFF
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
    output logic  [4:0] prom_pal_a,
    input  logic  [7:0] prom_pal_q,
    output logic  [7:0] prom_clut_a,
    input  logic  [7:0] prom_clut_q,
    output logic  [7:0] prom_slut_a,
    input  logic  [7:0] prom_slut_q,

    output logic signed [15:0] audio
);

/////////////////////////////  Clocks and video timing  /////////////////////////////

logic [3:0] div = 4'd0;
always_ff @(posedge clk) div <= div + 4'd1;

assign ce_pix = (div[2:0] == 3'd7);                 // 6.144 MHz
wire   cpu_ce = (div == 4'd15) & ~pause;            // 3.072 MHz
wire   sn_ce  = (div == 4'd7)  & ~pause;            // 3.072 MHz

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

// hcnt 256-511 = screen x 0-255, vcnt 256-511 = screen y 0-255 (visible 16-239), vcnt 248-255 = lines 256-263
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
wire irq_line   = line_start && vcnt == 9'd496;                                     // line 240
wire nmi_line   = line_start && ((vcnt[8] && vcnt[4:0] == 5'd0) || vcnt == 9'd248); // lines 0, 32 .. 224, 256

// Watchdog: A600 write kicks it; 128 frames without a kick resets the board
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
logic        cpu_mreq_n, cpu_wr_n, cpu_rfsh_n, cpu_m1_n, cpu_iorq_n;
logic        irq_ff = 1'b0, nmi_ff = 1'b0;

assign z80_0_i.reset_n = ~wd_rst;
assign z80_0_i.ce      = cpu_ce;
assign z80_0_i.wait_n  = 1'b1;
assign z80_0_i.int_n   = ~irq_ff;
assign z80_0_i.nmi_n   = ~nmi_ff;
assign z80_0_i.di      = cpu_di;
assign cpu_a      = z80_0_o.a;
assign cpu_do     = z80_0_o.dout;
assign cpu_mreq_n = z80_0_o.mreq_n;
assign cpu_wr_n   = z80_0_o.wr_n;
assign cpu_rfsh_n = z80_0_o.rfsh_n;
assign cpu_m1_n   = z80_0_o.m1_n;
assign cpu_iorq_n = z80_0_o.iorq_n;

wire mem    = ~cpu_mreq_n & cpu_rfsh_n;
wire cs_rom = mem && !cpu_a[15];                            // 0000-7FFF
wire cs_col = mem && cpu_a[15:10] == 6'b1000_00;            // 8000-83FF colour RAM
wire cs_vid = mem && cpu_a[15:10] == 6'b1000_01;            // 8400-87FF video RAM
wire cs_ram = mem && cpu_a[15:11] == 5'b1001_0;             // 9000-97FF RAM (sprite RAM 9003-9052)
wire cs_io  = mem && cpu_a[15:12] == 4'hA;                  // A000-AFFF
wire iack   = ~cpu_m1_n & ~cpu_iorq_n;

assign rom2_a = cpu_a;

wire wr_strobe = mem & ~cpu_wr_n & ~pause;
logic wr_d = 1'b0;
always_ff @(posedge clk) wr_d <= wr_strobe;
wire wr_edge = wr_strobe & ~wr_d;

// Hiscore: through the Z80 side of rpool 1 / 3 while the CPU is paused
wire hs_vid = hs_address[15:10] == 6'b1000_01;
wire hs_ram = hs_address[15:11] == 5'b1001_0;

logic [9:0]  tile_ram_a;
logic [7:0]  col_cpu_d, vid_cpu_d, ram_cpu_d, col_d, vid_d;
logic [10:0] sbuf_a;
logic [7:0]  sbuf_d;

assign pr_i[2].a_addr = {6'd0, cpu_a[9:0]};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr_strobe;
assign col_cpu_d      = pr_o[2].a_q;
assign pr_i[2].b_addr = {6'd0, tile_ram_a};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d          = pr_o[2].b_q;

assign pr_i[1].a_addr = {6'd0, pause ? hs_address[9:0] : cpu_a[9:0]};
assign pr_i[1].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[1].a_we   = pause ? hs_vid & hs_write : cs_vid & wr_strobe;
assign vid_cpu_d      = pr_o[1].a_q;
assign pr_i[1].b_addr = {6'd0, tile_ram_a};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d          = pr_o[1].b_q;

assign pr_i[3].a_addr = {5'd0, pause ? hs_address[10:0] : cpu_a[10:0]};
assign pr_i[3].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[3].a_we   = pause ? hs_ram & hs_write : cs_ram & wr_strobe;
assign ram_cpu_d      = pr_o[3].a_q;
assign pr_i[3].b_addr = {5'd0, sbuf_a};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign sbuf_d         = pr_o[3].b_q;

assign hs_data_out = hs_vid ? vid_cpu_d : ram_cpu_d;

// A800 SYSTEM, A880 INPUTS, A900 DSW1, A980 DSW2
logic [7:0] io_d;
always_comb begin
    if (cpu_a[11])
        case (cpu_a[8:7])
            2'd0: io_d = in0;
            2'd1: io_d = in1;
            2'd2: io_d = dsw0;
            2'd3: io_d = dsw1;
        endcase
    else
        io_d = 8'hFF;
end

always_comb begin
    if      (cs_rom) cpu_di = rom2_d;
    else if (cs_col) cpu_di = col_cpu_d;
    else if (cs_vid) cpu_di = vid_cpu_d;
    else if (cs_ram) cpu_di = ram_cpu_d;
    else if (cs_io)  cpu_di = io_d;
    else             cpu_di = 8'hFF;
end

/////////////////////////////  A000 control, interrupts, sound writes  /////////////////////////////

// A000: [3] NMI enable, [2] IRQ enable, [1:0] coin counters; A400: SN76489A write; A600: watchdog
logic [7:0] int_en = 8'h00;
logic [7:0] sn_d = 8'h00;
logic       sn_wr = 1'b0;

wire io_wr = cs_io && wr_edge && !cpu_a[11];
assign wd_kick = io_wr && cpu_a[10:9] == 2'd3;

always_ff @(posedge clk) begin
    sn_wr <= 1'b0;
    if (cpu_rst)
        int_en <= 8'h00;
    else if (io_wr) begin
        if (cpu_a[10:9] == 2'd0) int_en <= cpu_do;
        if (cpu_a[10:9] == 2'd2) begin
            sn_d  <= cpu_do;
            sn_wr <= 1'b1;
        end
    end
end

// IRQ is held until the Z80 acknowledges it; NMI is an edge, held low for the line
always_ff @(posedge clk) begin
    if (cpu_rst || iack)            irq_ff <= 1'b0;
    else if (irq_line && int_en[2]) irq_ff <= 1'b1;

    if (cpu_rst || line_start)      nmi_ff <= nmi_line && int_en[3] && !cpu_rst;
end

wire flip = crt_flip;

assign sn76489_i.rst  = reset;
assign sn76489_i.ce   = sn_ce;
assign sn76489_i.wr_n = ~sn_wr;
assign sn76489_i.cs_n = ~sn_wr;
assign sn76489_i.din  = sn_d;

/////////////////////////////  Tilemap: next line into the tile line buffer  /////////////////////////////

// Video RAM = code low byte; colour RAM [7] flip y, [6] flip x, [5] code bit 8, [4:0] colour.
// Tile ROM: 16 bytes per char, bytes 0-7 = columns 0-3 of rows 0-7, bytes 8-15 = columns 4-7; a byte holds four
// 2-bit pixels, pixel n = {bit n, bit n + 4}.
logic       bg_run = 1'b0;
logic       bg_buf;
logic [7:0] bg_ty;
logic [8:0] bg_x;

wire [7:0] bg_sx = bg_x[7:0] ^ {8{flip}};

logic       a_v, b_v, c_v, d_v, e_v, f_v;
logic [7:0] a_x, b_x, c_x, d_x, e_x, f_x;
logic [2:0] a_px, b_px;
logic [1:0] c_sel, d_sel;
logic [4:0] c_col, d_col;
logic [7:0] tile_clut_a;
logic [12:0] tile_rom_a;
logic [8:0] bgw_a;
logic [7:0] bgw_d;
logic       bgw_we = 1'b0;

assign rom1_a = {1'b0, tile_rom_a};

wire [2:0] c_fx  = b_px ^ {3{col_d[6]}};
wire [2:0] c_fy  = bg_ty[2:0] ^ {3{col_d[7]}};
wire [1:0] e_pen = {rom1_d[{1'b0, d_sel}], rom1_d[{1'b1, d_sel}]};

always_ff @(posedge clk) begin
    if (bg_run) begin
        bg_x <= bg_x + 9'd1;
        if (bg_x == 9'd255) bg_run <= 1'b0;
    end

    if (line_start) begin
        bg_ty  <= (vcnt[7:0] + 8'd1) ^ {8{flip}};
        bg_buf <= ~vcnt[0];
        bg_x   <= 9'd0;
        bg_run <= 1'b1;
    end

    // tile index -> video / colour RAM -> tile ROM -> colour lookup PROM -> line buffer
    a_v  <= bg_run;
    a_x  <= bg_x[7:0];
    a_px <= bg_sx[2:0];
    tile_ram_a <= {bg_ty[7:3], bg_sx[7:3]};

    b_v <= a_v; b_x <= a_x; b_px <= a_px;

    c_v   <= b_v;
    c_x   <= b_x;
    c_sel <= c_fx[1:0];
    c_col <= col_d[4:0];
    tile_rom_a <= {col_d[5], vid_d, c_fx[2], c_fy};

    d_v <= c_v; d_x <= c_x; d_sel <= c_sel; d_col <= c_col;

    e_v <= d_v;
    e_x <= d_x;
    tile_clut_a <= {1'b0, d_col, e_pen};

    f_v <= e_v; f_x <= e_x;

    bgw_we <= f_v;
    bgw_a  <= {bg_buf, f_x};
    bgw_d  <= {4'd0, prom_clut_q[3:0]};
end

assign prom_clut_a = tile_clut_a;

logic [8:0] bg_rd_a;
logic [7:0] bg_q;
assign pr_i[7].a_addr = {7'd0, bgw_a};
assign pr_i[7].a_d    = bgw_d;
assign pr_i[7].a_we   = bgw_we;
assign pr_i[7].b_addr = {7'd0, bg_rd_a};
assign pr_i[7].b_d    = 8'd0;
assign pr_i[7].b_we   = 1'b0;
assign bg_q = pr_o[7].b_q;

/////////////////////////////  Sprites: next line into the sprite line buffer  /////////////////////////////

// Sprite RAM 9003-9052: 20 x {attr, y, code, x}; attr [7] flip y, [6] flip x, [4:0] colour; top y = 241 - y.
// Sprite 0 is on top: slots are drawn 19 down to 0, each overwriting. Sprite ROM: 64 bytes per sprite, byte =
// {row[3], ~col[3:2], row[2:0]}, pixel n of a byte as the tiles. Lookup value 0 = transparent; the pen is the
// value with its low nibble bit-reversed.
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

assign pr_i[5].a_addr = {8'd0, clr0 ? clr_a : lb_wr_a};
assign pr_i[5].a_d    = clr0 ? 8'h00 : lb_wr_d;
assign pr_i[5].a_we   = clr0 | wr0;
assign pr_i[5].b_addr = {8'd0, lb_rd_a};
assign pr_i[5].b_d    = 8'd0;
assign pr_i[5].b_we   = 1'b0;
assign lb_q0 = pr_o[5].b_q;

assign pr_i[6].a_addr = {8'd0, clr1 ? clr_a : lb_wr_a};
assign pr_i[6].a_d    = clr1 ? 8'h00 : lb_wr_d;
assign pr_i[6].a_we   = clr1 | wr1;
assign pr_i[6].b_addr = {8'd0, lb_rd_a};
assign pr_i[6].b_d    = 8'd0;
assign pr_i[6].b_we   = 1'b0;
assign lb_q1 = pr_o[6].b_q;

wire [7:0] lb_q = rd_sel ? lb_q1 : lb_q0;

typedef enum logic [3:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_A3, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [4:0] sp_slot;
logic [7:0] sp_line;
logic [7:0] sp_attr;
logic [6:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

wire [9:0] sp_dy   = {2'b00, sp_line} + {2'b00, sbuf_d} - 10'd241;
wire       sp_clip = sp_line >= 8'd32 && sp_line < 8'd232;
wire [3:0] sp_col  = sp_attr[6] ? ~sp_k[3:0] : sp_k[3:0];
wire [8:0] sp_base = {2'b00, sp_slot, 2'b00} + 9'd3;

logic       p_v[2], q_v[2];
logic [1:0] p_sel[2];
logic [4:0] p_col[2];
logic [8:0] p_x[2], q_x[2];
logic [12:0] spr_rom_a;
logic [7:0] spr_slut_a;

assign rom0_a      = {2'b00, spr_rom_a};
assign prom_slut_a = spr_slut_a;

wire [1:0] p_pen = {rom0_d[{1'b0, p_sel[1]}], rom0_d[{1'b1, p_sel[1]}]};
wire [7:0] q_lut = prom_slut_q;

always_ff @(posedge clk) begin
    p_v[0]    <= sp_st == SP_PIX;
    p_sel[0]  <= sp_col[1:0];
    p_col[0]  <= sp_attr[4:0];
    p_x[0]    <= {1'b0, sp_x} + {5'd0, sp_k[3:0]};
    spr_rom_a <= {sp_code, sp_row[3], ~sp_col[3:2], sp_row[2:0]};
    p_v[1] <= p_v[0]; p_sel[1] <= p_sel[0]; p_col[1] <= p_col[0]; p_x[1] <= p_x[0];
    spr_slut_a <= {1'b0, p_col[1], p_pen};
    q_v[0] <= p_v[1];
    q_x[0] <= p_x[1];
    q_v[1] <= q_v[0];
    q_x[1] <= q_x[0];
    lb_wr   <= q_v[1] && !q_x[1][8] && q_lut != 8'd0;
    lb_wr_a <= q_x[1][7:0] ^ {8{flip}};
    lb_wr_d <= {3'b100, q_lut[4], q_lut[0], q_lut[1], q_lut[2], q_lut[3]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin sbuf_a <= {2'b00, sp_base} + 11'd1; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_clip && sp_dy[9:4] == 6'd0) begin
                sp_row <= sp_dy[3:0];
                sbuf_a <= {2'b00, sp_base};
                sp_st  <= SP_A0;
            end else if (sp_slot == 5'd0)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 5'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin sbuf_a <= {2'b00, sp_base} + 11'd2; sp_st <= SP_A1; end
        SP_A1: begin sp_attr <= sbuf_d; sbuf_a <= {2'b00, sp_base} + 11'd3; sp_st <= SP_A2; end
        SP_A2: begin sp_code <= sbuf_d[6:0]; sp_st <= SP_A3; end
        SP_A3: begin
            sp_x <= sbuf_d;
            if (sp_attr[7]) sp_row <= ~sp_row;
            sp_k  <= 5'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 5'd1;
            if (sp_k == 5'd15) begin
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
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{flip}};
        sp_buf  <= ~vcnt[0];
        sp_slot <= 5'd19;
        sp_st   <= SP_Y0;
    end
end

/////////////////////////////  Mixer and palette  /////////////////////////////

// Palette 00-0F = sprites (the bit-reversed lookup value), 10-1F = tiles
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic [4:0] pal_a;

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
                pal_a  <= lb_q[7] ? lb_q[4:0] : {1'b1, bg_q[3:0]};
                mix_st <= 3'd3;
            end
            3'd3: mix_st <= 3'd0;
            default: mix_st <= 3'd0;
        endcase
    end
end

assign prom_pal_a = pal_a;

// Red [2:0], green [5:3]: 1K / 470 / 220 ohm; blue [7:6]: 470 / 220 ohm
function automatic [7:0] dac3(input [2:0] b);
    dac3 = (b[0] ? 8'h21 : 8'h00) + (b[1] ? 8'h47 : 8'h00) + (b[2] ? 8'h97 : 8'h00);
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
            video_b <= dac3({prom_pal_q[7:6], 1'b0});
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

assign pr_i[0] = '0;
assign pr_i[4] = '0;
assign pr_i[8] = '0;

endmodule
