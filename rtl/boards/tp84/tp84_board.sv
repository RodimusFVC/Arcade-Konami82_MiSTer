//  Based on MAME tp84.cpp (Aaron Giles, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module tp84_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic        b84,
    output logic        ce_pix,

    input  logic  [7:0] in0,
    input  logic  [7:0] in1,
    input  logic  [7:0] in2,
    input  logic  [7:0] dsw0,
    input  logic  [7:0] dsw1,

    output logic [14:0] rom0_a,
    input  logic  [7:0] rom0_d,
    output logic [14:0] rom0b_a,
    input  logic  [7:0] rom0b_d,
    output logic [13:0] rom1_a,
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,
    input  logic  [7:0] rom2_d,
    output logic [12:0] rom3_a,
    input  logic  [7:0] rom3_d,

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

    output logic  [7:0] snd_latch,
    output logic        snd_irq,

    output chip_pool_pkg::m6809_i_t  m6809_0_i,
    input  chip_pool_pkg::m6809_o_t  m6809_0_o,
    output chip_pool_pkg::m6809_i_t  m6809_1_i,
    input  chip_pool_pkg::m6809_o_t  m6809_1_o,
    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic [7:0] prom_r_a,
    input  logic  [7:0] prom_r_q,
    output logic [7:0] prom_g_a,
    input  logic  [7:0] prom_g_q,
    output logic [7:0] prom_b_a,
    input  logic  [7:0] prom_b_q,
    output logic [7:0] prom_clut_a,
    input  logic  [7:0] prom_clut_q,
    output logic [7:0] prom_slut_a,
    input  logic  [7:0] prom_slut_q
);

logic [15:0] cpu_rom_a;
logic  [7:0] cpu_rom_d;
assign rom2_a    = cpu_rom_a;
assign cpu_rom_d = rom2_d;

logic [13:0] tile_rom_a;
logic  [7:0] tile_rom_d;
assign rom1_a     = tile_rom_a;
assign tile_rom_d = rom1_d;

logic [13:0] spr_rom_a;
assign rom0_a  = {1'b0, spr_rom_a};
assign rom0b_a = {1'b1, spr_rom_a};

logic [12:0] sub_rom_a;
wire   [7:0] sub_rom_d = rom3_d;
assign       rom3_a    = sub_rom_a;

logic [7:0] pal_a, pal_r, pal_g, pal_b;
assign prom_r_a = pal_a;
assign pal_r = prom_r_q;

assign prom_g_a = pal_a;
assign pal_g = prom_g_q;

assign prom_b_a = pal_a;
assign pal_b = prom_b_q;

logic [7:0] clut_a, clut_d;
assign prom_clut_a = clut_a;
assign clut_d = prom_clut_q;

logic [7:0] slut_a, slut_d;
assign prom_slut_a = slut_a;
assign slut_d = prom_slut_q;

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

assign ce_pix = (div[2:0] == 3'd7);
logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);

wire   fall_q = (div == 5'd23) & ~pause_x;
wire   fall_e = (div == 5'd31) & ~pause_x;
wire   sfall_q = (div == 5'd7)  & ~pause_x;
wire   sfall_e = (div == 5'd15) & ~pause_x;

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

// Watchdog clears only when the main CPU kicks after the sub CPU has written 0000-1FFF: both CPUs must run.
logic       wd_vb = 1'b0, wd_arm = 1'b0, wd_main, wd_sub;
logic [3:0] wd_cnt = 4'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || (wd_main && wd_arm))                  wd_cnt <= 4'd0;
    else if (ce_pix && !raw_vblank && wd_vb && !pause) wd_cnt <= wd_cnt + 4'd1;
    if (reset || wd_main)                              wd_arm <= 1'b0;
    else if (wd_sub)                                   wd_arm <= 1'b1;
end
wire wd_rst  = wd_cnt[3];
wire cpu_rst = reset | wd_rst;
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

wire vblank_start = ce_pix && hcnt == 9'd128 && vcnt == 9'd496;

logic [7:0] mainlatch = 8'h00;
wire flipx = mainlatch[4] ^ crt_flip;
wire flipy = mainlatch[5] ^ crt_flip;

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di;
logic        cpu_rw;
logic        irq_ff = 1'b0;

assign m6809_0_i.reset_n = ~wd_rst;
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
assign m6809_0_i.halt_n    = 1'b1;
assign m6809_0_i.irq_n  = ~irq_ff;
assign m6809_0_i.firq_n = 1'b1;
assign m6809_0_i.nmi_n  = 1'b1;
assign m6809_0_i.d      = cpu_di;
assign cpu_a  = m6809_0_o.a;
assign cpu_do = m6809_0_o.dout;
assign cpu_rw = m6809_0_o.rw;

wire io_sys  = b84 ? cpu_a[15:5] == 11'b0001_1010_000 : cpu_a[15:5] == 11'b0010_1000_000;
wire io_p1   = b84 ? cpu_a[15:5] == 11'b0001_1010_001 : cpu_a[15:5] == 11'b0010_1000_001;
wire io_p2   = b84 ? cpu_a[15:5] == 11'b0001_1010_010 : cpu_a[15:5] == 11'b0010_1000_010;
wire io_dsw1 = b84 ? cpu_a[15:5] == 11'b0001_1010_011 : cpu_a[15:5] == 11'b0010_1000_011;
wire io_pal  = io_sys;
wire io_lat  = b84 ? cpu_a[15:3] == 13'h0380 : cpu_a[15:3] == 13'h0600;
wire io_son  = b84 ? cpu_a[15:7] == 9'h03C   : cpu_a[15:9] == 7'h1C;
wire io_sda  = b84 ? cpu_a[15:7] == 9'h03D   : cpu_a[15:9] == 7'h1D;
wire io_scx  = b84 ? cpu_a[15:7] == 9'h03E   : cpu_a[15:9] == 7'h1E;
wire io_scy  = b84 ? cpu_a[15:7] == 9'h03F   : cpu_a[15:9] == 7'h1F;
wire cs_vid  = b84 ? cpu_a[15:11] == 5'b0000_0 : cpu_a[15:11] == 5'b0100_0;
wire cs_col  = b84 ? cpu_a[15:11] == 5'b0000_1 : cpu_a[15:11] == 5'b0100_1;
wire cs_shr  = b84 ? cpu_a[15:11] == 5'b0001_0 : cpu_a[15:11] == 5'b0101_0;
wire cs_rom  = cpu_a[15];

assign cpu_rom_a = {1'b1, cpu_a[14:0]};

wire wr = fall_e & ~cpu_rw;

logic [10:0] tile_ram_a;
logic  [7:0] vid_cpu_d, col_cpu_d, vid_d, col_d;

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

logic [15:0] sub_a;
logic  [7:0] sub_do;
logic        sub_rw;
logic  [7:0] shr_cpu_d, shr_sub_d;
wire         sub_wr  = sfall_e & ~sub_rw;
wire         scs_shr = sub_a[15:11] == 5'b1000_0;
wire         hs_shr  = b84 ? hs_address[15:11] == 5'b0001_0 : hs_address[15:11] == 5'b0101_0;

wire [10:0] ram_shr_aa = pause ? hs_address[10:0] : cpu_a[10:0];
assign pr_i[0].a_addr = {5'd0, ram_shr_aa};
assign pr_i[0].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[0].a_we   = pause ? hs_shr & hs_write : cs_shr & wr;
assign shr_cpu_d = pr_o[0].a_q;
wire [10:0] ram_shr_ba = sub_a[10:0];
assign pr_i[0].b_addr = {5'd0, ram_shr_ba};
assign pr_i[0].b_d    = sub_do;
assign pr_i[0].b_we   = scs_shr & sub_wr;
assign shr_sub_d = pr_o[0].b_q;

assign hs_data_out = shr_cpu_d;

always_comb begin
    if      (cs_rom)  cpu_di = cpu_rom_d;
    else if (io_sys)  cpu_di = in0;
    else if (io_p1)   cpu_di = in1;
    else if (io_p2)   cpu_di = in2;
    else if (io_dsw1) cpu_di = dsw0;
    else if (io_lat)  cpu_di = dsw1;
    else if (cs_vid)  cpu_di = vid_cpu_d;
    else if (cs_col)  cpu_di = col_cpu_d;
    else if (cs_shr)  cpu_di = shr_cpu_d;
    else              cpu_di = 8'hFF;
end

logic [7:0] sound_latch = 8'h00;
logic [7:0] scroll_x = 8'h00, scroll_y = 8'h00;
logic [4:0] pal_bank = 5'd0;
logic       son = 1'b0;

always_ff @(posedge clk) begin
    son <= 1'b0;
    if (cpu_rst) begin
        mainlatch <= 8'h00;
        pal_bank  <= 5'd0;
    end else if (wr) begin
        if (io_lat) mainlatch[cpu_a[2:0]] <= cpu_do[0];
        if (io_pal) pal_bank <= cpu_do[4:0];
        if (io_sda) sound_latch <= cpu_do;
        if (io_son) son <= 1'b1;
        if (io_scx) scroll_x <= cpu_do;
        if (io_scy) scroll_y <= cpu_do;
    end
end

always_ff @(posedge clk) begin
    if (cpu_rst || !mainlatch[0]) irq_ff <= 1'b0;
    else if (vblank_start)      irq_ff <= 1'b1;
end

logic [7:0] sub_di;
logic       sirq_ff = 1'b0, sirq_en = 1'b0;

assign m6809_1_i.reset_n = ~wd_rst;
// MC6809E E / Q levels (pool m6809_1): each falls on its pulse (sfall_e / sfall_q); Q rises 8 clk and E 16 clk after the
// E fall (Q fall to E fall = 8 clk here); a withheld fall holds the level = the cycle stretched (pause, waits)
logic [5:0] eq_c1 = 6'd63;
logic       e_c1_r = 1'b0, q_c1_r = 1'b0;
wire        e_c1 = sfall_e ? 1'b0 : (eq_c1 == 6'd15) ? 1'b1 : e_c1_r;
wire        q_c1 = sfall_q ? 1'b0 : (eq_c1 == 6'd7)  ? 1'b1 : q_c1_r;
always_ff @(posedge clk) begin
    e_c1_r <= e_c1;  q_c1_r <= q_c1;
    if (sfall_e)               eq_c1 <= 6'd0;
    else if (eq_c1 != 6'd63) eq_c1 <= eq_c1 + 6'd1;
end
assign m6809_1_i.cen4      = 1'b0;
assign m6809_1_i.e         = e_c1;
assign m6809_1_i.q         = q_c1;
assign m6809_1_i.mrdy      = 1'b1;
assign m6809_1_i.dmabreq_n = 1'b1;
assign m6809_1_i.tsc       = 1'b0;
assign m6809_1_i.halt_n    = 1'b1;
assign m6809_1_i.irq_n  = ~sirq_ff;
assign m6809_1_i.firq_n = 1'b1;
assign m6809_1_i.nmi_n  = 1'b1;
assign m6809_1_i.d      = sub_di;
assign sub_a  = m6809_1_o.a;
assign sub_do = m6809_1_o.dout;
assign sub_rw = m6809_1_o.rw;

wire scs_beam = sub_a[15:13] == 3'b001;
wire scs_irq  = sub_a[15:13] == 3'b010;
wire scs_ram  = sub_a[15:11] == 5'b0110_0;
wire scs_rom  = sub_a[15:13] == 3'b111;

assign sub_rom_a = sub_a[12:0];

logic [10:0] obj_a;
logic  [7:0] obj_d, sram_sub_d;
wire [10:0] ram_sub_aa = sub_a[10:0];
assign pr_i[3].a_addr = {5'd0, ram_sub_aa};
assign pr_i[3].a_d    = sub_do;
assign pr_i[3].a_we   = scs_ram & sub_wr;
assign sram_sub_d = pr_o[3].a_q;
wire [10:0] ram_sub_ba = obj_a;
assign pr_i[3].b_addr = {5'd0, ram_sub_ba};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign obj_d = pr_o[3].b_q;

always_comb begin
    if      (scs_rom)  sub_di = sub_rom_d;
    else if (scs_shr)  sub_di = shr_sub_d;
    else if (scs_ram)  sub_di = sram_sub_d;
    else if (scs_beam) sub_di = vcnt[7:0];
    else               sub_di = 8'hFF;
end

assign wd_main = wr && (b84 ? cpu_a[15:9] == 7'h0C : cpu_a[15:11] == 5'b0010_0);
assign wd_sub  = sub_wr && sub_a[15:13] == 3'b000;

always_ff @(posedge clk) begin
    if (cpu_rst)                    sirq_en <= 1'b0;
    else if (scs_irq & sub_wr)      sirq_en <= sub_do[0];
    if (cpu_rst || !sirq_en)        sirq_ff <= 1'b0;
    else if (vblank_start)          sirq_ff <= 1'b1;
end

wire [2:0] ph = div[2:0];
logic       t_fg;
logic [7:0] t_x, t_y, t_attr;
logic [1:0] t_p;
logic [3:0] t_col;

wire [1:0] t_pix = {tile_rom_d[3 - t_p], tile_rom_d[7 - t_p]};
wire       in_fg = hcnt[7:4] == 4'h0 || hcnt[7:4] == 4'hF;
wire [7:0] lx    = hcnt[7:0] ^ {8{flipx}};
wire [7:0] ly    = vcnt[7:0] ^ {8{flipy}};
wire [7:0] tx    = in_fg ? lx : lx + scroll_x;
wire [7:0] ty    = in_fg ? ly : ly + scroll_y;

always_ff @(posedge clk) begin
    case (ph)
        3'd0: begin
            tile_ram_a <= {in_fg, ty[7:3], tx[7:3]};
            t_fg <= in_fg;
            t_x  <= tx;
            t_y  <= ty;
        end
        3'd2: begin
            tile_rom_a <= {col_d[5:4], vid_d, t_x[2] ^ col_d[6], t_y[2:0] ^ {3{col_d[7]}}};
            t_attr <= col_d;
            t_p    <= t_x[1:0] ^ {2{col_d[6]}};
        end
        3'd4: clut_a <= {pal_bank[4:3], t_attr[3:0], t_pix};
        3'd6: t_col <= clut_d[3:0];
        default: ;
    endcase
end

logic       rd_sel;
logic       sp_buf;
logic [7:0] lb_rd_a;
logic [7:0] lb_q0, lb_q1;
logic [7:0] lb_wr_a;
logic [3:0] lb_wr_d;
logic       lb_wr;
logic [7:0] clr_a;
logic       clr_wr;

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

// HREV / VREV do not reach the sprite path (schematic); only CRT Flip turns sprites.
typedef enum logic [3:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_A3, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [4:0] sp_slot;
logic [7:0] sp_line;
logic [7:0] sp_attr;
logic [7:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

wire [7:0] sp_dy = sp_line + obj_d + 8'd16;

wire [3:0] sp_src = sp_attr[6] ? sp_k[3:0] : ~sp_k[3:0];
logic       p_v[2], q_v[2];
logic [1:0] p_p[2];
logic [3:0] p_col[2];
logic [8:0] p_x[2], q_x[2];

wire [1:0] pp    = p_p[1];
wire [3:0] p_pen = {rom0b_d[3 - pp], rom0b_d[7 - pp], rom0_d[3 - pp], rom0_d[7 - pp]};

always_ff @(posedge clk) begin
    p_v[0]   <= sp_st == SP_PIX;
    p_p[0]   <= sp_src[1:0];
    p_col[0] <= sp_attr[3:0];
    p_x[0]   <= {1'b0, sp_x} + {5'd0, sp_k[3:0]};
    spr_rom_a <= {sp_code, sp_row[3], sp_src[3:2], sp_row[2:0]};
    p_v[1] <= p_v[0]; p_p[1] <= p_p[0]; p_col[1] <= p_col[0]; p_x[1] <= p_x[0];
    slut_a <= {p_col[1], p_pen};
    q_v[0] <= p_v[1];
    q_x[0] <= p_x[1];
    q_v[1] <= q_v[0];
    q_x[1] <= q_x[0];
    lb_wr   <= q_v[1] && !q_x[1][8] && slut_d[3:0] != 4'd0;
    lb_wr_a <= q_x[1][7:0] ^ {8{crt_flip}};
    lb_wr_d <= slut_d[3:0];
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin obj_a <= {6'b111_101, 5'd0} + {4'd0, sp_slot, 2'd3}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_dy[7:4] == 4'd0) begin
                sp_row <= sp_dy[3:0];
                obj_a  <= {6'b111_101, 5'd0} + {4'd0, sp_slot, 2'd2};
                sp_st  <= SP_A0;
            end else if (sp_slot == 5'd0)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 5'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin obj_a <= {6'b111_101, 5'd0} + {4'd0, sp_slot, 2'd1}; sp_st <= SP_A1; end
        SP_A1: begin sp_attr <= obj_d; obj_a <= {6'b111_101, 5'd0} + {4'd0, sp_slot, 2'd0}; sp_st <= SP_A2; end
        SP_A2: begin sp_code <= obj_d; sp_st <= SP_A3; end
        SP_A3: begin
            sp_x <= obj_d;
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

    if (ce_pix && hcnt == 9'd128) begin
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{crt_flip}};
        sp_buf  <= ~vcnt[0];
        sp_slot <= 5'd23;
        sp_st   <= SP_Y0;
    end
end

logic [3:0] s1_tcol, s1_spr, lb_hold;
logic       s1_fg;
logic       hs_d, vs_d, hb_d, vb_d;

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
        s1_tcol <= t_col;
        s1_fg   <= t_fg;
        s1_spr  <= lb_hold;
        hb_d    <= raw_hblank;
        vb_d    <= raw_vblank;
        hs_d    <= raw_hs;
        vs_d    <= raw_vs;
    end
    if (ph == 3'd0)
        pal_a <= (!s1_fg && s1_spr != 4'd0) ? {1'b0, pal_bank[2:0], s1_spr} : {1'b1, pal_bank[2:0], s1_tcol};
end

function automatic [7:0] dac4(input [3:0] b);
    case (b)
        4'd0:  dac4 = 8'd0;   4'd1:  dac4 = 8'd14;  4'd2:  dac4 = 8'd31;  4'd3:  dac4 = 8'd45;
        4'd4:  dac4 = 8'd66;  4'd5:  dac4 = 8'd80;  4'd6:  dac4 = 8'd96;  4'd7:  dac4 = 8'd111;
        4'd8:  dac4 = 8'd144; 4'd9:  dac4 = 8'd159; 4'd10: dac4 = 8'd175; 4'd11: dac4 = 8'd189;
        4'd12: dac4 = 8'd210; 4'd13: dac4 = 8'd224; 4'd14: dac4 = 8'd241; default: dac4 = 8'd255;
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
            video_r <= dac4(pal_r[3:0]);
            video_g <= dac4(pal_g[3:0]);
            video_b <= dac4(pal_b[3:0]);
        end
    end
end

assign snd_latch = sound_latch;
assign snd_irq   = son;

assign pr_i[4] = '0;
assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
