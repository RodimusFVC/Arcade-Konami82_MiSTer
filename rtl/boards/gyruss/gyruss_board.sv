//  Based on MAME gyruss.cpp (Nicola Salmoria, Couriersud, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module gyruss_board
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
    input  logic  [7:0] dsw2,

    output logic [14:0] rom0_a,
    input  logic  [7:0] rom0_d,
    output logic [14:0] rom0b_a,
    input  logic  [7:0] rom0b_d,
    output logic [13:0] rom1_a,
    input  logic  [7:0] rom1_d,
    output logic [15:0] rom2_a,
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

    output logic        wd_reset,
    output logic  [7:0] snd_latch,
    output logic        snd_irq,

    output chip_pool_pkg::z80r_i_t   z80_0_i,
    input  chip_pool_pkg::z80r_o_t   z80_0_o,
    output chip_pool_pkg::m6809_i_t  m6809_0_i,
    input  chip_pool_pkg::m6809_o_t  m6809_0_o,
    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic [8:0] prom_lut_a,
    input  logic  [7:0] prom_lut_q,
    output logic [4:0] prom_pal_a,
    input  logic  [7:0] prom_pal_q
);

logic [8:0] lut_a;
logic [7:0] lut_d;
assign prom_lut_a = lut_a;
assign lut_d = prom_lut_q;

logic [4:0] pal_a;
logic [7:0] pal_d;
assign prom_pal_a = pal_a;
assign pal_d = prom_pal_q;

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

assign ce_pix = (div[2:0] == 3'd7);
wire   cpu_ce = (div[3:0] == 4'd15) & ~pause;
wire   fall_q = (div == 5'd23) & ~pause;
wire   fall_e = (div == 5'd31) & ~pause;

logic [8:0] hcnt = 9'd116;
logic [7:0] vcnt = 8'd0;

always_ff @(posedge clk) begin
    if (ce_pix) begin
        if (hcnt == 9'd511) begin
            hcnt <= 9'd116;
            vcnt <= vcnt + 8'd1;
        end else
            hcnt <= hcnt + 9'd1;
    end
end

wire [8:0] hs_on  = 9'd176 + {{4{h_adj[3]}}, h_adj, 1'b0};
wire [7:0] vs_beg = 8'd248 + {{4{v_adj[3]}}, v_adj};
wire [7:0] vs_dist = vcnt - vs_beg;

wire raw_hblank = ~hcnt[8];
wire raw_vblank = (vcnt < 8'd16) || (vcnt >= 8'd240);

logic       wd_vb = 1'b0, wd_kick;
logic [3:0] wd_cnt = 4'd0;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                              wd_cnt <= 4'd0;
    else if (ce_pix && !raw_vblank && wd_vb && !pause) wd_cnt <= wd_cnt + 4'd1;
end
wire wd_rst  = wd_cnt[3];
wire cpu_rst = reset | wd_rst;
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 8'd3);

logic [7:0] mainlatch = 8'h00;
wire tflip = mainlatch[5] ^ crt_flip;

logic [15:0] cpu_a;
logic  [7:0] cpu_do, cpu_di;
logic        cpu_mreq_n, cpu_rd_n, cpu_wr_n, cpu_rfsh_n;
logic        nmi_ff = 1'b0;

assign z80_0_i.reset_n = ~wd_rst;
assign z80_0_i.ce    = cpu_ce;
assign z80_0_i.int_n = 1'b1;
assign z80_0_i.nmi_n = ~nmi_ff;
assign z80_0_i.di    = cpu_di;
assign cpu_a = z80_0_o.a;
assign cpu_do = z80_0_o.dout;
assign cpu_mreq_n = z80_0_o.mreq_n;
assign cpu_rd_n = z80_0_o.rd_n;
assign cpu_wr_n = z80_0_o.wr_n;
assign cpu_rfsh_n = z80_0_o.rfsh_n;

wire mem     = ~cpu_mreq_n & cpu_rfsh_n;
wire cs_rom  = mem && cpu_a < 16'h6000;
wire cs_col  = mem && cpu_a[15:10] == 6'b1000_00;
wire cs_vid  = mem && cpu_a[15:10] == 6'b1000_01;
wire cs_ram  = mem && cpu_a[15:12] == 4'h9;
wire cs_shr  = mem && cpu_a[15:11] == 5'b1010_0;
wire cs_io   = mem && cpu_a[15:12] == 4'hC;

assign rom0_a = cpu_a[14:0];

wire wr_strobe = ~cpu_wr_n;
logic wr_d = 1'b0;
always_ff @(posedge clk) wr_d <= wr_strobe;
wire wr_edge = wr_strobe & ~wr_d;

logic [9:0] tile_ram_a;
logic [7:0] col_cpu_d, vid_cpu_d, col_d, vid_d;

wire [9:0] ram_col_aa = cpu_a[9:0];
assign pr_i[2].a_addr = {6'd0, ram_col_aa};
assign pr_i[2].a_d    = cpu_do;
assign pr_i[2].a_we   = cs_col & wr_strobe;
assign col_cpu_d = pr_o[2].a_q;
wire [9:0] ram_col_ba = tile_ram_a;
assign pr_i[2].b_addr = {6'd0, ram_col_ba};
assign pr_i[2].b_d    = 8'd0;
assign pr_i[2].b_we   = 1'b0;
assign col_d = pr_o[2].b_q;

wire [9:0] ram_vid_aa = cpu_a[9:0];
assign pr_i[1].a_addr = {6'd0, ram_vid_aa};
assign pr_i[1].a_d    = cpu_do;
assign pr_i[1].a_we   = cs_vid & wr_strobe;
assign vid_cpu_d = pr_o[1].a_q;
wire [9:0] ram_vid_ba = tile_ram_a;
assign pr_i[1].b_addr = {6'd0, ram_vid_ba};
assign pr_i[1].b_d    = 8'd0;
assign pr_i[1].b_we   = 1'b0;
assign vid_d = pr_o[1].b_q;

logic [7:0] ram_cpu_d;
wire        hs_cs = hs_address[15:12] == 4'h9;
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

logic [15:0] sub_a;
logic  [7:0] sub_do;
logic        sub_rw;
logic  [7:0] shr_main_d, shr_sub_d;
wire         sub_cs_shr = sub_a[15:11] == 5'b0110_0;
wire         sub_wr     = fall_e & ~sub_rw;

wire [10:0] ram_shared_aa = cpu_a[10:0];
assign pr_i[3].a_addr = {5'd0, ram_shared_aa};
assign pr_i[3].a_d    = cpu_do;
assign pr_i[3].a_we   = cs_shr & wr_strobe;
assign shr_main_d = pr_o[3].a_q;
wire [10:0] ram_shared_ba = sub_a[10:0];
assign pr_i[3].b_addr = {5'd0, ram_shared_ba};
assign pr_i[3].b_d    = sub_do;
assign pr_i[3].b_we   = sub_cs_shr & sub_wr;
assign shr_sub_d = pr_o[3].b_q;

logic [7:0] io_d;
always_comb begin
    case (cpu_a[8:5])
        4'b0000: io_d = dsw1;
        4'b0100: io_d = in0;
        4'b0101: io_d = in1;
        4'b0110: io_d = in2;
        4'b0111: io_d = dsw0;
        4'b1000: io_d = dsw2;
        default: io_d = 8'hFF;
    endcase
end

always_comb begin
    if      (cs_rom) cpu_di = rom0_d;
    else if (cs_col) cpu_di = col_cpu_d;
    else if (cs_vid) cpu_di = vid_cpu_d;
    else if (cs_ram) cpu_di = ram_cpu_d;
    else if (cs_shr) cpu_di = shr_main_d;
    else if (cs_io)  cpu_di = io_d;
    else             cpu_di = 8'hFF;
end

logic [7:0] sound_latch = 8'h00;
logic [5:0] snd_pulse = 6'd0;

assign wd_kick  = cs_io && wr_edge && cpu_a[8:7] == 2'b00;
assign wd_reset = wd_rst;

always_ff @(posedge clk) begin
    if (snd_pulse != 6'd0) snd_pulse <= snd_pulse - 6'd1;
    if (cpu_rst) begin
        mainlatch <= 8'h00;
        snd_pulse <= 6'd0;
    end else if (cs_io && wr_edge) begin
        if (cpu_a[8:7] == 2'b01) snd_pulse <= 6'd63;
        if (cpu_a[8:7] == 2'b10) sound_latch <= cpu_do;
        if (cpu_a[8:7] == 2'b11) mainlatch[cpu_a[2:0]] <= cpu_do[0];
    end
end

wire vblank_start = ce_pix && hcnt == 9'd116 && vcnt == 8'd240;
always_ff @(posedge clk) begin
    if (cpu_rst)                   nmi_ff <= 1'b0;
    else if (!mainlatch[0])        nmi_ff <= 1'b0;
    else if (vblank_start)         nmi_ff <= 1'b1;
end

logic  [7:0] sub_di, sub_bus;
logic        sub_lic;
logic        sub_irq = 1'b0, sub_irq_en = 1'b0;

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
assign m6809_0_i.irq_n  = ~sub_irq;
assign m6809_0_i.firq_n = 1'b1;
assign m6809_0_i.nmi_n  = 1'b1;
assign m6809_0_i.d      = sub_di;
assign sub_a = m6809_0_o.a;
assign sub_do = m6809_0_o.dout;
assign sub_rw = m6809_0_o.rw;
assign sub_lic = m6809_0_o.lic;

logic lic_q = 1'b0, pfx_q = 1'b0;
wire  op_fetch = (lic_q && sub_a[15:4] != 12'hFFF) || pfx_q;

function automatic [7:0] k1_key(input [15:0] a);
    case ({a[3], a[1]})
        2'b00: k1_key = 8'h22;
        2'b01: k1_key = 8'h82;
        2'b10: k1_key = 8'h28;
        2'b11: k1_key = 8'h88;
    endcase
endfunction

assign sub_di = op_fetch ? sub_bus ^ k1_key(sub_a) : sub_bus;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        lic_q <= 1'b0;
        pfx_q <= 1'b0;
    end else if (fall_e) begin
        lic_q <= sub_lic;
        pfx_q <= op_fetch && (sub_di == 8'h10 || sub_di == 8'h11);
    end
end

wire sub_cs_scan = sub_a[15:13] == 3'b000;
wire sub_cs_irq  = sub_a[15:13] == 3'b001;
wire sub_cs_ram  = sub_a[15:11] == 5'b0100_0;
wire sub_cs_rom  = sub_a[15:13] == 3'b111;

assign rom0b_a = {2'b11, sub_a[12:0]};

logic [10:0] spr_ram_a;
logic  [7:0] sub_ram_d, spr_d;
wire [10:0] ram_sub_aa = sub_a[10:0];
assign pr_i[4].a_addr = {5'd0, ram_sub_aa};
assign pr_i[4].a_d    = sub_do;
assign pr_i[4].a_we   = sub_cs_ram & sub_wr;
assign sub_ram_d = pr_o[4].a_q;
wire [10:0] ram_sub_ba = spr_ram_a;
assign pr_i[4].b_addr = {5'd0, ram_sub_ba};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;
assign spr_d = pr_o[4].b_q;

always_comb begin
    if      (sub_cs_scan) sub_bus = vcnt;
    else if (sub_cs_ram)  sub_bus = sub_ram_d;
    else if (sub_cs_shr)  sub_bus = shr_sub_d;
    else if (sub_cs_rom)  sub_bus = rom0b_d;
    else                  sub_bus = 8'hFF;
end

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        sub_irq_en <= 1'b0;
        sub_irq    <= 1'b0;
    end else begin
        if (sub_cs_irq & sub_wr) sub_irq_en <= sub_do[0];
        if (!sub_irq_en)         sub_irq <= 1'b0;
        else if (vblank_start)   sub_irq <= 1'b1;
    end
end

logic [7:0] fetch_x;
logic [7:0] fetch_y;
logic [3:0] fetch_st = 4'd0;
logic [7:0] nxt_attr, nxt_d0, nxt_d1, cur_attr, cur_d0, cur_d1;
logic [8:0] nxt_code;
logic [2:0] nxt_row;
logic [12:0] tile_rom_a;

assign rom1_a = {1'b0, tile_rom_a};

always_ff @(posedge clk) begin
    if (ce_pix && hcnt[2:0] == 3'd0) begin
        fetch_x  <= (hcnt[7:0] + 8'd8) ^ {8{tflip}};
        fetch_y  <= vcnt ^ {8{tflip}};
        fetch_st <= 4'd1;
    end else begin
        case (fetch_st)
            4'd1: begin tile_ram_a <= {fetch_y[7:3], fetch_x[7:3]}; fetch_st <= 4'd2; end
            4'd2: fetch_st <= 4'd3;
            4'd3: begin
                nxt_attr <= col_d;
                nxt_code <= {col_d[5], vid_d};
                nxt_row  <= fetch_y[2:0] ^ {3{col_d[7]}};
                fetch_st <= 4'd4;
            end
            4'd4: begin tile_rom_a <= {nxt_code, 1'b0, nxt_row}; fetch_st <= 4'd5; end
            4'd5: begin tile_rom_a <= {nxt_code, 1'b1, nxt_row}; fetch_st <= 4'd6; end
            4'd6: begin nxt_d0 <= rom1_d; fetch_st <= 4'd7; end
            4'd7: begin nxt_d1 <= rom1_d; fetch_st <= 4'd0; end
            default: fetch_st <= 4'd0;
        endcase
    end

    if (ce_pix && hcnt[2:0] == 3'd7) begin
        cur_attr <= nxt_attr;
        cur_d0   <= nxt_d0;
        cur_d1   <= nxt_d1;
    end
end

wire [2:0] tpx   = hcnt[2:0] ^ {3{tflip}} ^ {3{cur_attr[6]}};
wire [7:0] tbyte = tpx[2] ? cur_d1 : cur_d0;
wire [1:0] tpen  = {tbyte[3 - tpx[1:0]], tbyte[7 - tpx[1:0]]};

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

typedef enum logic [3:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_A3, SP_A4,
                           SP_R0, SP_R1, SP_R2, SP_R3, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [5:0] sp_slot;
logic [7:0] sp_line;
logic [7:0] sp_x, sp_c1, sp_attr;
logic [3:0] sp_row;
logic       sp_xh;
logic [1:0] sp_k;
logic [7:0] sp_lo, sp_hi;
logic [13:0] sp_rom;

wire [7:0] sp_base = 8'h40 + {sp_slot, 2'b00};
wire [9:0] sp_dy   = {2'b00, sp_line} + {2'b00, spr_d} - 10'd241;
wire [2:0] sp_srcx = {sp_xh, sp_k};
wire [2:0] sp_dx   = sp_attr[6] ? sp_srcx : ~sp_srcx;
wire [8:0] sp_px   = {1'b0, sp_x} + {6'd0, sp_dx};
wire [3:0] sp_pen  = {sp_hi[3 - sp_k], sp_hi[7 - sp_k], sp_lo[3 - sp_k], sp_lo[7 - sp_k]};

always_ff @(posedge clk) begin
    lb_wr <= 1'b0;
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin spr_ram_a <= {3'b000, sp_base + 8'd3}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_dy[9:4] == 6'd0) begin
                sp_row    <= sp_dy[3:0];
                spr_ram_a <= {3'b000, sp_base};
                sp_st     <= SP_A0;
            end else if (sp_slot == 6'd0)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 6'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin spr_ram_a <= {3'b000, sp_base + 8'd1}; sp_st <= SP_A1; end
        SP_A1: begin sp_x <= spr_d; spr_ram_a <= {3'b000, sp_base + 8'd2}; sp_st <= SP_A2; end
        SP_A2: begin sp_c1 <= spr_d; sp_st <= SP_A3; end
        SP_A3: begin
            sp_attr <= spr_d;
            if (spr_d[7]) sp_row <= ~sp_row;
            sp_xh   <= 1'b0;
            sp_st   <= SP_A4;
        end
        SP_A4: begin sp_rom <= {sp_attr[5], sp_c1[7:1], sp_row[3], sp_c1[0], sp_xh, sp_row[2:0]}; sp_st <= SP_R0; end
        SP_R0: begin rom2_a <= {1'b0, 1'b0, sp_rom}; sp_st <= SP_R1; end
        SP_R1: begin rom2_a <= {1'b0, 1'b1, sp_rom}; sp_st <= SP_R2; end
        SP_R2: begin sp_lo <= rom2_d; sp_st <= SP_R3; end
        SP_R3: begin sp_hi <= rom2_d; sp_k <= 2'd0; sp_st <= SP_PIX; end
        SP_PIX: begin
            if (!sp_px[8] && sp_pen != 4'd0) begin
                lb_wr_a <= sp_px[7:0] ^ {8{crt_flip}};
                lb_wr_d <= {sp_attr[3:0], sp_pen};
                lb_wr   <= 1'b1;
            end
            sp_k <= sp_k + 2'd1;
            if (sp_k == 2'd3) begin
                if (!sp_xh) begin
                    sp_xh <= 1'b1;
                    sp_st <= SP_A4;
                end else if (sp_slot == 6'd0)
                    sp_st <= SP_IDLE;
                else begin
                    sp_slot <= sp_slot - 6'd1;
                    sp_st   <= SP_Y0;
                end
            end
        end
        default: sp_st <= SP_IDLE;
    endcase

    if (ce_pix && hcnt == 9'd116) begin
        sp_line <= (vcnt + 8'd1) ^ {8{crt_flip}};
        sp_buf  <= ~vcnt[0];
        sp_slot <= 6'd47;
        sp_st   <= SP_Y0;
    end
end

logic [3:0] s1_tcol;
logic       s1_pri;
logic [1:0] s1_tpen;
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic       s2_spr;

always_ff @(posedge clk) begin
    clr_wr <= 1'b0;

    if (ce_pix) begin
        s1_tcol <= cur_attr[3:0];
        s1_pri  <= cur_attr[4];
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
            3'd1: mix_st <= 3'd2;
            3'd2: begin
                if (!hb_d) clr_wr <= 1'b1;
                s2_spr <= ~s1_pri && lb_q[3:0] != 4'd0;
                lut_a  <= (~s1_pri && lb_q[3:0] != 4'd0) ? {1'b0, lb_q} : {3'b100, s1_tcol, s1_tpen};
                mix_st <= 3'd3;
            end
            3'd3: mix_st <= 3'd4;
            3'd4: begin pal_a <= {~s2_spr, lut_d[3:0]}; mix_st <= 3'd5; end
            3'd5: mix_st <= 3'd6;
            3'd6: mix_st <= 3'd0;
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
        2'd0: dac2 = 8'd0; 2'd1: dac2 = 8'd79; 2'd2: dac2 = 8'd168; default: dac2 = 8'd247;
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
assign snd_irq   = snd_pulse != 6'd0;

assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
