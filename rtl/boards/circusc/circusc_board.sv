//  Based on MAME circusc.cpp (Nicola Salmoria, Chris Hardy, Couriersud, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module circusc_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic  [7:0] in0,
    input  logic  [7:0] in1,
    input  logic  [7:0] in2,
    input  logic  [7:0] dsw0,
    input  logic  [7:0] dsw1,

    output logic [14:0] rom0_a,
    input  logic  [7:0] rom0_d,
    output logic [13:0] rom1_a,
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,
    input  logic  [7:0] rom2_d,
    output logic [13:0] rom3_a,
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
    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic [7:0] prom_slut_a,
    input  logic  [7:0] prom_slut_q,
    output logic [7:0] prom_clut_a,
    input  logic  [7:0] prom_clut_q,
    output logic [4:0] prom_pal_a,
    input  logic  [7:0] prom_pal_q
);

logic [15:0] cpu_rom_a;
logic  [7:0] cpu_rom_d;
assign rom2_a    = cpu_rom_a;
assign cpu_rom_d = rom2_d;

logic [14:0] spr_rom_a;
logic  [7:0] spr_rom_d;
assign rom0_a    = spr_rom_a;
assign spr_rom_d = rom0_d;

logic [13:0] tile_rom_a;
logic  [7:0] tile_rom_d;
assign rom1_a     = tile_rom_a;
assign tile_rom_d = rom1_d;

logic [13:0] sprhi_a;
wire   [7:0] sprhi_d = rom3_d;
assign       rom3_a  = sprhi_a;

logic [7:0] slut_a, slut_d;
assign prom_slut_a = slut_a;
assign slut_d = prom_slut_q;

logic [7:0] clut_a, clut_d;
assign prom_clut_a = clut_a;
assign clut_d = prom_clut_q;

logic [4:0] pal_a;
logic [7:0] pal_d;
assign prom_pal_a = pal_a;
assign pal_d = prom_pal_q;

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

assign ce_pix = (div[2:0] == 3'd7);
logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);

wire   fall_q = (div == 5'd23) & ~pause_x;
wire   fall_e = (div == 5'd31) & ~pause_x;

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

logic       wd_vb = 1'b0, wd_kick;
logic [3:0] wd_cnt = 4'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                      wd_cnt <= 4'd0;
    else if (ce_pix && raw_vblank && !wd_vb && !pause)  wd_cnt <= wd_cnt + 4'd1;
end
wire wd_rst  = wd_cnt[3];
wire cpu_rst = reset | wd_rst;
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

wire vblank_start = ce_pix && hcnt == 9'd128 && vcnt == 9'd496;

logic [7:0] mainlatch = 8'h00;
wire flip = mainlatch[0] ^ crt_flip;

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di, bus_d;
logic        cpu_rw, cpu_lic;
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
assign cpu_a = m6809_0_o.a;
assign cpu_do = m6809_0_o.dout;
assign cpu_rw = m6809_0_o.rw;
assign cpu_lic = m6809_0_o.lic;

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

wire cs_latch = cpu_a[15:10] == 6'b0000_00;
wire cs_slat  = cpu_a[15:10] == 6'b0000_10;
wire cs_son   = cpu_a[15:10] == 6'b0000_11;
wire cs_in    = cpu_a[15:10] == 6'b0001_00;
wire cs_dsw1  = cpu_a[15:10] == 6'b0001_01;
wire cs_dsw2  = cpu_a[15:10] == 6'b0001_10;
wire cs_scrl  = cpu_a[15:10] == 6'b0001_11;
wire cs_ram   = cpu_a[15:12] == 4'h2;
wire cs_col   = cpu_a[15:10] == 6'b0011_00;
wire cs_vid   = cpu_a[15:10] == 6'b0011_01;
wire cs_obj   = cpu_a[15:11] == 5'b0011_1;
wire cs_rom   = cpu_a >= 16'h6000;
wire cs_wdog  = cpu_a[15:10] == 6'b0000_01;

assign cpu_rom_a = cpu_a;

wire wr = fall_e & ~cpu_rw;

logic [9:0] tile_ram_a;
logic [7:0] col_cpu_d, vid_cpu_d, col_d, vid_d, hs_work_d;
wire        hs_vid = hs_address[15:10] == 6'b0011_01;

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

wire [9:0] ram_vid_aa = pause ? hs_address[9:0] : cpu_a[9:0];
assign pr_i[1].a_addr = {6'd0, ram_vid_aa};
assign pr_i[1].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[1].a_we   = pause ? hs_vid & hs_write : cs_vid & wr;
assign vid_cpu_d = pr_o[1].a_q;
wire [9:0] ram_vid_ba = tile_ram_a;
assign pr_i[1].b_addr = {6'd0, ram_vid_ba};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d = pr_o[1].b_q;

logic  [9:0] obj_cp_a;
logic  [7:0] obj_cpu_d, obj_cp_d;
wire [9:0] ram_obj_aa = cpu_a[9:0];
assign pr_i[3].a_addr = {6'd0, ram_obj_aa};
assign pr_i[3].a_d    = cpu_do;
assign pr_i[3].a_we   = cs_obj & wr;
assign obj_cpu_d = pr_o[3].a_q;
wire [9:0] ram_obj_ba = obj_cp_a;
assign pr_i[3].b_addr = {6'd0, ram_obj_ba};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign obj_cp_d = pr_o[3].b_q;

logic [7:0] ram_cpu_d;
wire        hs_cs = hs_address[15:12] == 4'h2;
wire [11:0] ram_work_aa = cpu_a[11:0];
assign pr_i[0].a_addr = {4'd0, ram_work_aa};
assign pr_i[0].a_d    = cpu_do;
assign pr_i[0].a_we   = cs_ram & wr;
assign ram_cpu_d = pr_o[0].a_q;
wire [11:0] ram_work_ba = hs_address[11:0];
assign pr_i[0].b_addr = {4'd0, ram_work_ba};
assign pr_i[0].b_d    = hs_data_in;
assign pr_i[0].b_we   = hs_cs & hs_write;
assign hs_work_d = pr_o[0].b_q;

assign hs_data_out = hs_vid ? vid_cpu_d : hs_work_d;

always_comb begin
    if      (cs_rom)  bus_d = cpu_rom_d;
    else if (cs_in)   case (cpu_a[1:0])
                          2'd0: bus_d = in0;
                          2'd1: bus_d = in1;
                          2'd2: bus_d = in2;
                          2'd3: bus_d = 8'hFF;
                      endcase
    else if (cs_dsw1) bus_d = dsw0;
    else if (cs_dsw2) bus_d = dsw1;
    else if (cs_ram)  bus_d = ram_cpu_d;
    else if (cs_col)  bus_d = col_cpu_d;
    else if (cs_vid)  bus_d = vid_cpu_d;
    else if (cs_obj)  bus_d = obj_cpu_d;
    else              bus_d = 8'hFF;
end

logic [7:0] sound_latch = 8'h00;

assign wd_kick = cs_wdog & wr;
logic [7:0] scroll = 8'h00;
logic       son = 1'b0;

always_ff @(posedge clk) begin
    son <= 1'b0;
    if (cpu_rst) begin
        mainlatch <= 8'h00;
    end else if (wr) begin
        if (cs_latch) mainlatch[cpu_a[2:0]] <= cpu_do[0];
        if (cs_slat)  sound_latch <= cpu_do;
        if (cs_son)   son <= 1'b1;
        if (cs_scrl)  scroll <= cpu_do;
    end
end

always_ff @(posedge clk) begin
    if (cpu_rst || !mainlatch[1]) irq_ff <= 1'b0;
    else if (vblank_start)      irq_ff <= 1'b1;
end

logic [8:0] cp_cnt = 9'd256;
logic [7:0] cp_wa[2];
logic       cp_v[2];
logic [7:0] sbuf_a, sbuf_d;

wire [7:0] ram_sbuf_aa = cp_wa[1];
assign pr_i[4].a_addr = {8'd0, ram_sbuf_aa};
assign pr_i[4].a_d    = obj_cp_d;
assign pr_i[4].a_we   = cp_v[1];
wire [7:0] ram_sbuf_ba = sbuf_a;
assign pr_i[4].b_addr = {8'd0, ram_sbuf_ba};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;
assign sbuf_d = pr_o[4].b_q;

always_ff @(posedge clk) begin
    cp_v[0]  <= ~cp_cnt[8];
    cp_wa[0] <= cp_cnt[7:0];
    cp_v[1]  <= cp_v[0];
    cp_wa[1] <= cp_wa[0];
    if (vblank_start)    cp_cnt <= 9'd0;
    else if (~cp_cnt[8]) cp_cnt <= cp_cnt + 9'd1;
    obj_cp_a <= {1'b0, mainlatch[5], cp_cnt[7:0]};
end

logic [7:0] fetch_x;
logic [7:0] fetch_y;
logic [2:0] fetch_row;
logic [3:0] fetch_st = 4'd0;
logic [7:0] nxt_attr, cur_attr;
logic [8:0] nxt_code;
logic [7:0] nxt_d[4], cur_d[4];
logic [2:0] nxt_row;

wire [7:0] scrolled_y = fetch_y + scroll;

always_ff @(posedge clk) begin
    if (ce_pix && hcnt[2:0] == 3'd0) begin
        fetch_x  <= (hcnt[7:0] + 8'd8) ^ {8{flip}};
        fetch_y  <= vcnt[7:0] ^ {8{flip}};
        fetch_st <= 4'd1;
    end else begin
        case (fetch_st)
            4'd1: begin
                if (fetch_x[7:3] >= 5'd10) begin
                    tile_ram_a <= {scrolled_y[7:3], fetch_x[7:3]};
                    fetch_row  <= scrolled_y[2:0];
                end else begin
                    tile_ram_a <= {fetch_y[7:3], fetch_x[7:3]};
                    fetch_row  <= fetch_y[2:0];
                end
                fetch_st <= 4'd2;
            end
            4'd2: fetch_st <= 4'd3;
            4'd3: begin
                nxt_attr <= col_d;
                nxt_code <= {col_d[5], vid_d};
                nxt_row  <= fetch_row ^ {3{col_d[7]}};
                fetch_st <= 4'd4;
            end
            4'd4: begin tile_rom_a <= {nxt_code, nxt_row, 2'd0}; fetch_st <= 4'd5; end
            4'd5: begin tile_rom_a <= {nxt_code, nxt_row, 2'd1}; fetch_st <= 4'd6; end
            4'd6: begin tile_rom_a <= {nxt_code, nxt_row, 2'd2}; nxt_d[0] <= tile_rom_d; fetch_st <= 4'd7; end
            4'd7: begin tile_rom_a <= {nxt_code, nxt_row, 2'd3}; nxt_d[1] <= tile_rom_d; fetch_st <= 4'd8; end
            4'd8: begin nxt_d[2] <= tile_rom_d; fetch_st <= 4'd9; end
            4'd9: begin nxt_d[3] <= tile_rom_d; fetch_st <= 4'd0; end
            default: fetch_st <= 4'd0;
        endcase
    end

    if (ce_pix && hcnt[2:0] == 3'd7) begin
        cur_attr <= nxt_attr;
        cur_d    <= nxt_d;
    end
end

wire [2:0] tpx  = hcnt[2:0] ^ {3{flip}} ^ {3{cur_attr[6]}};
wire [7:0] tbyt = cur_d[tpx[2:1]];
wire [3:0] tpen = tpx[0] ? tbyt[3:0] : tbyt[7:4];

logic       rd_sel;
logic       sp_buf;
logic [7:0] lb_rd_a;
logic [7:0] lb_q0, lb_q1;
logic [7:0] lb_wr_a, lb_wr_d;
logic       lb_wr;
logic [7:0] clr_a;
logic       clr_wr;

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
logic [7:0] sp_attr;
logic [8:0] sp_code;
logic [7:0] sp_x;
logic [3:0] sp_row;
logic [4:0] sp_k;

wire [8:0] sp_dy = {1'b0, sp_line} - {1'b0, sbuf_d};

wire [3:0] sp_src = sp_attr[6] ? ~sp_k[3:0] : sp_k[3:0];
wire [15:0] sp_ra = {sp_code, sp_row, sp_src[3:1]};
logic       p_v[2], q_v[2];
logic       p_lo[2];
logic [1:0] p_sel[2];
logic [3:0] p_col[2];
logic [8:0] p_x[2], q_x[2];

wire [7:0] p_byte = p_sel[1][1] ? sprhi_d : spr_rom_d;
wire [3:0] p_pen  = p_lo[1] ? p_byte[3:0] : p_byte[7:4];

always_ff @(posedge clk) begin
    p_v[0]   <= sp_st == SP_PIX && sp_ra[15:14] != 2'b11;
    p_lo[0]  <= sp_src[0];
    p_sel[0] <= sp_ra[15:14];
    p_col[0] <= sp_attr[3:0];
    p_x[0]   <= {1'b0, sp_x} + {5'd0, sp_k[3:0]};
    spr_rom_a <= sp_ra[14:0];
    sprhi_a   <= sp_ra[13:0];
    p_v[1] <= p_v[0]; p_lo[1] <= p_lo[0]; p_sel[1] <= p_sel[0]; p_col[1] <= p_col[0]; p_x[1] <= p_x[0];
    slut_a <= {p_col[1], p_pen};
    q_v[0] <= p_v[1];
    q_x[0] <= p_x[1];
    q_v[1] <= q_v[0];
    q_x[1] <= q_x[0];
    lb_wr   <= q_v[1] && !q_x[1][8] && slut_d[3:0] != 4'd0;
    lb_wr_a <= q_x[1][7:0] ^ {8{flip}};
    lb_wr_d <= {4'd0, slut_d[3:0]};
end

always_ff @(posedge clk) begin
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin sbuf_a <= {sp_slot, 2'd3}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_dy[8:4] == 5'd0) begin
                sp_row <= sp_dy[3:0];
                sbuf_a <= {sp_slot, 2'd1};
                sp_st  <= SP_A0;
            end else if (sp_slot == 6'd63)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot + 6'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin sbuf_a <= {sp_slot, 2'd0}; sp_st <= SP_A1; end
        SP_A1: begin sp_attr <= sbuf_d; sbuf_a <= {sp_slot, 2'd2}; sp_st <= SP_A2; end
        SP_A2: begin sp_code <= {sp_attr[5], sbuf_d}; sp_st <= SP_A3; end
        SP_A3: begin
            sp_x <= sbuf_d;
            if (sp_attr[7]) sp_row <= ~sp_row;
            sp_k  <= 5'd0;
            sp_st <= SP_PIX;
        end
        SP_PIX: begin
            sp_k <= sp_k + 5'd1;
            if (sp_k == 5'd15) begin
                if (sp_slot == 6'd63)
                    sp_st <= SP_IDLE;
                else begin
                    sp_slot <= sp_slot + 6'd1;
                    sp_st   <= SP_Y0;
                end
            end
        end
        default: sp_st <= SP_IDLE;
    endcase

    if (ce_pix && hcnt == 9'd128) begin
        sp_line <= (vcnt[7:0] + 8'd1) ^ {8{flip}};
        sp_buf  <= ~vcnt[0];
        sp_slot <= 6'd0;
        sp_st   <= SP_Y0;
    end
end

logic [3:0] s1_tcol, s1_tpen;
logic       s1_tcat;
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic       s2_spr;
logic [3:0] s2_sv;

always_ff @(posedge clk) begin
    clr_wr <= 1'b0;

    if (ce_pix) begin
        s1_tcol <= cur_attr[3:0];
        s1_tcat <= cur_attr[4];
        s1_tpen <= tpen;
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
            3'd1: begin clut_a <= {s1_tcol, s1_tpen}; mix_st <= 3'd2; end
            3'd2: begin
                if (!hb_d) clr_wr <= 1'b1;
                s2_spr <= s1_tcat && lb_q[3:0] != 4'd0;
                s2_sv  <= lb_q[3:0];
                mix_st <= 3'd3;
            end
            3'd3: begin pal_a <= s2_spr ? {1'b0, s2_sv} : {1'b1, clut_d[3:0]}; mix_st <= 3'd4; end
            3'd4: mix_st <= 3'd5;
            3'd5: mix_st <= 3'd0;
            default: mix_st <= 3'd0;
        endcase
    end
end

function automatic [7:0] dac3(input [2:0] b);
    case (b)
        3'd0: dac3 = 8'd0;   3'd1: dac3 = 8'd33;  3'd2: dac3 = 8'd71;  3'd3: dac3 = 8'd104;
        3'd4: dac3 = 8'd151; 3'd5: dac3 = 8'd184; 3'd6: dac3 = 8'd222; default: dac3 = 8'd255;
    endcase
endfunction

function automatic [7:0] dac2(input [1:0] b);
    case (b)
        2'd0: dac2 = 8'd0; 2'd1: dac2 = 8'd80; 2'd2: dac2 = 8'd171; default: dac2 = 8'd251;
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
            video_r <= dac3(pal_d[2:0]);
            video_g <= dac3(pal_d[5:3]);
            video_b <= dac2(pal_d[7:6]);
        end
    end
end

assign snd_latch = sound_latch;
assign snd_irq   = son;

assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
