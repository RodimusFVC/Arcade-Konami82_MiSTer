//  Based on MAME timeplt.cpp (Nicola Salmoria, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module timeplt_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [1:0] sub,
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

    output chip_pool_pkg::z80r_i_t   z80_0_i,
    input  chip_pool_pkg::z80r_o_t   z80_0_o,
    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output logic [14:0] fba_wa,
    output logic  [9:0] fba_wd,
    output logic        fba_we,
    output logic [14:0] fba_ra,
    input  logic  [9:0] fba_q,

    output logic [14:0] fbb_wa,
    output logic  [9:0] fbb_wd,
    output logic        fbb_we,
    output logic [14:0] fbb_ra,
    input  logic  [9:0] fbb_q,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o,
    output logic [8:0] prom_lut_a,
    input  logic  [7:0] prom_lut_q,
    output logic [4:0] prom_pal0_a,
    input  logic  [7:0] prom_pal0_q,
    output logic [4:0] prom_pal1_a,
    input  logic  [7:0] prom_pal1_q
);

logic [14:0] cpu_rom_a;
logic  [7:0] cpu_rom_d;
assign rom0_a    = cpu_rom_a;
assign cpu_rom_d = rom0_d;

logic [13:0] tile_rom_a;
logic  [7:0] tile_rom_d;
assign rom1_a     = tile_rom_a;
assign tile_rom_d = rom1_d;

logic [13:0] spr_rom_a;
logic  [7:0] spr_rom_d;
assign rom2_a    = {2'b00, spr_rom_a};
assign spr_rom_d = rom2_d;

logic [8:0] lut_a;
logic [7:0] lut_d;
assign prom_lut_a = lut_a;
assign lut_d = prom_lut_q;

logic [4:0] pal_a;
logic [7:0] pal0_d, pal1_d;
assign prom_pal0_a = pal_a;
assign pal0_d = prom_pal0_q;

assign prom_pal1_a = pal_a;
assign pal1_d = prom_pal1_q;

logic [3:0] div = 4'd0;
always_ff @(posedge clk) div <= div + 4'd1;

assign ce_pix = (div[2:0] == 3'd7);
logic [1:0] pause_d = 2'b00;
always_ff @(posedge clk) pause_d <= {pause_d[0], pause};
wire pause_x = pause | (|pause_d);

wire   cpu_ce = (div == 4'd15) & ~pause_x;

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

logic [7:0] mainlatch = 8'h00;
wire is_ps     = sub == 2'd1;
wire is_bk     = sub[1];
logic hop_status = 1'b0;
wire tflip     = ~mainlatch[1];
wire video_en  = mainlatch[4] | is_ps;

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

wire mem    = ~cpu_mreq_n & cpu_rfsh_n;
wire cs_rom = mem && cpu_a < 16'h6000;
wire cs_col = mem && cpu_a[15:10] == 6'b1010_00;
wire cs_vid = mem && cpu_a[15:10] == 6'b1010_01;
wire cs_ram = mem && cpu_a[15:11] == 5'b1010_1;
wire cs_spr = mem && cpu_a[15:12] == 4'hB;
wire cs_io  = mem && cpu_a[15:12] == 4'hC;
wire cs_xram = mem && is_bk && cpu_a[15:11] == 5'b0110_0;
wire cs_prot = mem && is_ps && cpu_a == 16'h6004;

assign cpu_rom_a = cpu_a[14:0];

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

logic [7:0] ram_cpu_d, hs_work_d;
wire        hs_cs  = hs_address[15:11] == 5'b1010_1;
wire        hs_spr = hs_address[15:12] == 4'hB && !hs_address[10];
wire [10:0] ram_work_aa = cpu_a[10:0];
assign pr_i[0].a_addr = {5'd0, ram_work_aa};
assign pr_i[0].a_d    = cpu_do;
assign pr_i[0].a_we   = cs_ram & wr_strobe;
assign ram_cpu_d = pr_o[0].a_q;
wire [10:0] ram_work_ba = hs_address[10:0];
assign pr_i[0].b_addr = {5'd0, ram_work_ba};
assign pr_i[0].b_d    = hs_data_in;
assign pr_i[0].b_we   = hs_cs & hs_write;
assign hs_work_d = pr_o[0].b_q;

logic [7:0] xram_d;
wire [10:0] ram_x_aa = cpu_a[10:0];
assign pr_i[7].a_addr = {5'd0, ram_x_aa};
assign pr_i[7].a_d    = cpu_do;
assign pr_i[7].a_we   = cs_xram & wr_strobe;
assign xram_d = pr_o[7].a_q;
assign pr_i[7].b_addr = 16'd0;
assign pr_i[7].b_d    = 8'd0;
assign pr_i[7].b_we   = 1'b0;

logic [7:0] spr_ram_a;
logic [7:0] spr1_cpu_d, spr2_cpu_d, spr1_d, spr2_d;

wire [7:0] ram_spr1_aa = pause ? hs_address[7:0] : cpu_a[7:0];
assign pr_i[3].a_addr = {8'd0, ram_spr1_aa};
assign pr_i[3].a_d    = pause ? hs_data_in : cpu_do;
assign pr_i[3].a_we   = pause ? hs_spr & hs_write : cs_spr & ~cpu_a[10] & wr_strobe;
assign spr1_cpu_d = pr_o[3].a_q;
wire [7:0] ram_spr1_ba = spr_ram_a;
assign pr_i[3].b_addr = {8'd0, ram_spr1_ba};
assign pr_i[3].b_d    = 8'd0;
assign pr_i[3].b_we   = 1'b0;
assign spr1_d = pr_o[3].b_q;

assign hs_data_out = hs_spr ? spr1_cpu_d : hs_work_d;

wire [7:0] ram_spr2_aa = cpu_a[7:0];
assign pr_i[4].a_addr = {8'd0, ram_spr2_aa};
assign pr_i[4].a_d    = cpu_do;
assign pr_i[4].a_we   = cs_spr & cpu_a[10] & wr_strobe;
assign spr2_cpu_d = pr_o[4].a_q;
wire [7:0] ram_spr2_ba = spr_ram_a;
assign pr_i[4].b_addr = {8'd0, ram_spr2_ba};
assign pr_i[4].b_d    = 8'd0;
assign pr_i[4].b_we   = 1'b0;
assign spr2_d = pr_o[4].b_q;

logic [7:0] io_d;
always_comb begin
    case (cpu_a[9:8])
        2'b00:   io_d = vcnt[7:0];
        2'b10:   io_d = dsw1;
        2'b11:   case (cpu_a[6:5])
                     2'b00: io_d = in0;
                     2'b01: io_d = is_bk ? {in1[7:2], ~hop_status, in1[0]} : in1;
                     2'b10: io_d = in2;
                     2'b11: io_d = dsw0;
                 endcase
        default: io_d = 8'hFF;
    endcase
end

always_comb begin
    if      (cs_rom) cpu_di = cpu_rom_d;
    else if (cs_col) cpu_di = col_cpu_d;
    else if (cs_vid) cpu_di = vid_cpu_d;
    else if (cs_ram) cpu_di = ram_cpu_d;
    else if (cs_spr) cpu_di = cpu_a[10] ? spr2_cpu_d : spr1_cpu_d;
    else if (cs_io)  cpu_di = io_d;
    else if (cs_xram) cpu_di = xram_d;
    else if (cs_prot) cpu_di = 8'h80;
    else             cpu_di = 8'hFF;
end

logic [7:0] sound_latch = 8'h00;

assign wd_kick  = cs_io && wr_edge && cpu_a[9:8] == 2'b10;
assign wd_reset = wd_rst;

always_ff @(posedge clk) begin
    if (cpu_rst) begin
        mainlatch <= 8'h00;
    end else if (cs_io && wr_edge) begin
        if (cpu_a[9:8] == 2'b00) sound_latch <= cpu_do;
        if (cpu_a[9:8] == 2'b11 && cpu_a[7:4] == 4'h0) mainlatch[cpu_a[3:1]] <= cpu_do[0];
    end
end

wire vblank_start = ce_pix && hcnt == 9'd128 && vcnt == 9'd496;
wire vblank_end   = ce_pix && hcnt == 9'd128 && vcnt == 9'd272;
always_ff @(posedge clk) begin
    if (cpu_rst)                   nmi_ff <= 1'b0;
    else if (is_ps) begin
        if (vblank_start)          nmi_ff <= 1'b1;
        else if (vblank_end)       nmi_ff <= 1'b0;
    end
    else if (!mainlatch[0])        nmi_ff <= 1'b0;
    else if (vblank_start)         nmi_ff <= 1'b1;
end

localparam logic [22:0] HOP_LAST = 23'd4915199;
logic        hop_power = 1'b0, hop_run = 1'b0, hop_motor_d = 1'b0;
logic [22:0] hop_cnt = 23'd0;
always_ff @(posedge clk) begin
    hop_motor_d <= mainlatch[5];
    if (reset || !is_bk) begin
        hop_power <= 1'b0; hop_status <= 1'b0; hop_run <= 1'b0;
    end else begin
        if (hop_run && !pause) hop_cnt <= hop_cnt + 23'd1;
        if (mainlatch[5] && !hop_motor_d && !hop_power) begin
            hop_power <= 1'b1; hop_status <= 1'b0; hop_run <= 1'b1; hop_cnt <= 23'd0;
        end else if (!mainlatch[5] && hop_motor_d && hop_power) begin
            hop_power <= 1'b0;
            if (!hop_status) hop_run <= 1'b0;
        end else if (hop_run && hop_cnt == HOP_LAST) begin
            hop_status <= ~hop_status;
            hop_cnt    <= 23'd0;
            if (!hop_power) hop_run <= 1'b0;
        end
    end
end

logic [7:0] fetch_x;
logic [7:0] fetch_y;
logic [3:0] fetch_st = 4'd0;
logic [7:0] nxt_attr, nxt_d0, nxt_d1, cur_attr, cur_d0, cur_d1;
logic [9:0] nxt_code;
logic [2:0] nxt_row;

always_ff @(posedge clk) begin
    if (ce_pix && hcnt[2:0] == 3'd0) begin
        fetch_x  <= (hcnt[7:0] + 8'd8) ^ {8{tflip}};
        fetch_y  <= vcnt[7:0] ^ {8{tflip}};
        fetch_st <= 4'd1;
    end else begin
        case (fetch_st)
            4'd1: begin tile_ram_a <= {fetch_y[7:3], fetch_x[7:3]}; fetch_st <= 4'd2; end
            4'd2: fetch_st <= 4'd3;
            4'd3: begin
                nxt_attr   <= col_d;
                nxt_code   <= is_bk ? {col_d[6:5], vid_d} : {1'b0, col_d[5], vid_d};
                nxt_row    <= fetch_y[2:0] ^ {3{col_d[7] & ~is_bk}};
                fetch_st   <= 4'd4;
            end
            4'd4: begin tile_rom_a <= {nxt_code, 1'b0, nxt_row}; fetch_st <= 4'd5; end
            4'd5: begin tile_rom_a <= {nxt_code, 1'b1, nxt_row}; fetch_st <= 4'd6; end
            4'd6: begin nxt_d0 <= tile_rom_d; fetch_st <= 4'd7; end
            4'd7: begin nxt_d1 <= tile_rom_d; fetch_st <= 4'd0; end
            default: fetch_st <= 4'd0;
        endcase
    end

    if (ce_pix && hcnt[2:0] == 3'd7) begin
        cur_attr <= nxt_attr;
        cur_d0   <= nxt_d0;
        cur_d1   <= nxt_d1;
    end
end

wire [2:0] tpx   = hcnt[2:0] ^ {3{tflip}} ^ {3{cur_attr[6] & ~is_bk}};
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

typedef enum logic [3:0] { SP_IDLE, SP_Y0, SP_Y1, SP_Y2, SP_A0, SP_A1, SP_A2, SP_A3, SP_R0, SP_R1, SP_PIX } sp_state_t;
sp_state_t  sp_st = SP_IDLE;
logic [4:0] sp_slot;
logic [7:0] sp_line;
logic [7:0] sp_x, sp_code, sp_attr;
logic [3:0] sp_row;
logic [1:0] sp_grp;
logic [1:0] sp_k;
logic [7:0] sp_byte;

wire [9:0] sp_dy = {2'b00, sp_line} + {2'b00, spr2_d} - 10'd241;
wire [3:0] sp_srcx  = {sp_grp, sp_k};
wire [3:0] sp_dx    = sp_attr[6] ? sp_srcx : ~sp_srcx;
wire [8:0] sp_px    = {1'b0, sp_x} + {5'd0, sp_dx};
wire [1:0] sp_pen   = is_bk ? {sp_byte[7 - sp_k], sp_byte[3 - sp_k]}
                            : {sp_byte[3 - sp_k], sp_byte[7 - sp_k]};

always_ff @(posedge clk) begin
    lb_wr <= 1'b0;
    case (sp_st)
        SP_IDLE: ;
        SP_Y0: begin spr_ram_a <= {2'b00, sp_slot, 1'b1}; sp_st <= SP_Y1; end
        SP_Y1: sp_st <= SP_Y2;
        SP_Y2: begin
            if (sp_dy[9:4] == 6'd0) begin
                sp_row    <= sp_dy[3:0];
                spr_ram_a <= {2'b00, sp_slot, 1'b0};
                sp_st     <= SP_A0;
            end else if (sp_slot == 5'd8)
                sp_st <= SP_IDLE;
            else begin
                sp_slot <= sp_slot - 5'd1;
                sp_st   <= SP_Y0;
            end
        end
        SP_A0: begin spr_ram_a <= {2'b00, sp_slot, 1'b1}; sp_st <= SP_A1; end
        SP_A1: begin sp_x <= spr1_d; sp_attr <= spr2_d; sp_st <= SP_A2; end
        SP_A2: begin
            sp_code <= {spr1_d[7] & (sub != 2'd2), spr1_d[6:0]};
            if (sp_attr[7]) sp_row <= ~sp_row;
            sp_grp  <= 2'd0;
            sp_st   <= SP_A3;
        end
        SP_A3: begin spr_rom_a <= {sp_code, sp_row[3], sp_grp, sp_row[2:0]}; sp_st <= SP_R0; end
        SP_R0: sp_st <= SP_R1;
        SP_R1: begin sp_byte <= spr_rom_d; sp_k <= 2'd0; sp_st <= SP_PIX; end
        SP_PIX: begin
            if (!sp_px[8] && sp_pen != 2'd0) begin
                lb_wr_a <= sp_px[7:0];
                lb_wr_d <= {sp_attr[5:0], sp_pen};
                lb_wr   <= 1'b1;
            end
            sp_k <= sp_k + 2'd1;
            if (sp_k == 2'd3) begin
                sp_grp <= sp_grp + 2'd1;
                if (sp_grp != 2'd3)
                    sp_st <= SP_A3;
                else if (sp_slot == 5'd8)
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
        sp_line <= vcnt[7:0] + 8'd1;
        sp_buf  <= ~vcnt[0];
        sp_slot <= 5'd31;
        sp_st   <= SP_Y0;
    end
end

logic [4:0] s1_tcol;
logic       s1_pri;
logic [1:0] s1_tpen;
logic       hs_d, vs_d, hb_d, vb_d;
logic [2:0] mix_st = 3'd0;
logic       s2_spr;
logic [4:0] fb_pix;
wire  [4:0] pal_live = {~s2_spr, lut_d[3:0]};

always_ff @(posedge clk) begin
    clr_wr <= 1'b0;

    if (ce_pix) begin
        s1_tcol <= cur_attr[4:0];
        s1_pri  <= is_bk ? cur_attr[7] : cur_attr[4];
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
                s2_spr <= ~s1_pri && lb_q[1:0] != 2'd0;
                lut_a  <= (~s1_pri && lb_q[1:0] != 2'd0) ? {1'b0, lb_q} : {2'b10, s1_tcol, s1_tpen};
                mix_st <= 3'd3;
            end
            3'd3: mix_st <= 3'd4;
            3'd4: begin pal_a <= crt_flip ? fb_pix : pal_live; mix_st <= 3'd5; end
            3'd5: mix_st <= 3'd6;
            3'd6: mix_st <= 3'd0;
            default: mix_st <= 3'd0;
        endcase
    end
end

// The game multiplexes the cloud sprites off the beam (C000 read): draw in board line order; CRT Flip shows a rotated frame buffer.
logic        fb_w = 1'b0;
logic  [1:0] fb_ok = 2'd0;
logic  [7:0] px_h, px_v;
logic  [4:0] fb_even;
logic [14:0] fb_wa, fb_ra;
logic  [9:0] fb_wd;
logic        fb_we = 1'b0;
logic        fb_rbuf, fb_rhalf;
wire   [7:0] px_row = px_v - 8'd16;
wire   [7:0] rd_row = 8'd239 - vcnt[7:0];
wire   [7:0] rd_col = ~hcnt[7:0];

always_ff @(posedge clk) begin
    fb_we <= 1'b0;
    if (vblank_start) begin
        fb_w <= ~fb_w;
        if (fb_ok != 2'd2) fb_ok <= fb_ok + 2'd1;
    end
    if (!crt_flip) fb_ok <= 2'd0;
    if (ce_pix) begin
        px_h     <= hcnt[7:0];
        px_v     <= vcnt[7:0];
        fb_ra    <= {rd_row, rd_col[7:1]};
        fb_rhalf <= rd_col[0];
        fb_rbuf  <= ~fb_w;
    end else if (mix_st == 3'd4 && !hb_d && !vb_d && crt_flip) begin
        if (!px_h[0]) fb_even <= pal_live;
        else begin
            fb_wa <= {px_row, px_h[7:1]};
            fb_wd <= {pal_live, fb_even};
            fb_we <= 1'b1;
        end
    end
end

assign fba_wa = fb_wa;
assign fba_wd = fb_wd;
assign fba_we = fb_we & ~fb_w;
assign fba_ra = fb_ra;

assign fbb_wa = fb_wa;
assign fbb_wd = fb_wd;
assign fbb_we = fb_we & fb_w;
assign fbb_ra = fb_ra;
wire [9:0] fb_q  = fb_rbuf ? fbb_q : fba_q;
assign fb_pix = fb_rhalf ? fb_q[9:5] : fb_q[4:0];

function automatic [7:0] dac5(input [4:0] b);
    dac5 = (b[0] ? 8'h19 : 8'h00) + (b[1] ? 8'h24 : 8'h00) + (b[2] ? 8'h35 : 8'h00) +
           (b[3] ? 8'h40 : 8'h00) + (b[4] ? 8'h4D : 8'h00);
endfunction

always_ff @(posedge clk) begin
    if (ce_pix) begin
        video_hblank <= hb_d;
        video_vblank <= vb_d;
        video_hs     <= hs_d;
        video_vs     <= vs_d;
        if (hb_d | vb_d | ~video_en | (crt_flip & ~fb_ok[1])) begin
            video_r <= 8'd0;
            video_g <= 8'd0;
            video_b <= 8'd0;
        end else begin
            video_r <= dac5(pal1_d[5:1]);
            video_g <= dac5({pal0_d[2:0], pal1_d[7:6]});
            video_b <= dac5(pal0_d[7:3]);
        end
    end
end

assign snd_latch = sound_latch;
assign snd_irq   = mainlatch[2];
assign snd_mute  = mainlatch[3];

assign pr_i[8] = '0;

endmodule
