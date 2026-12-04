//  Based on MAME tutankhm.cpp, tutankhm_v.cpp, junofrst.cpp (Mirko Buffoni, Chris Hardy, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module tutankhm_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic        juno,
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
    output logic [14:0] blt_rom_a,
    input  logic  [7:0] blt_rom_d,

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

    output chip_pool_pkg::k084_i_t k084_0_i,
    input  chip_pool_pkg::k084_o_t k084_0_o,

    output logic        wd_reset,
    output logic  [7:0] snd_latch,
    output logic        snd_irq,
    output logic        snd_mute,

    output chip_pool_pkg::m6809_i_t  m6809_0_i,
    input  chip_pool_pkg::m6809_o_t  m6809_0_o,
    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    output logic [14:0] bmp_a_addr,
    output logic  [7:0] bmp_a_d,
    output logic        bmp_a_we,
    input  logic  [7:0] bmp_a_q,
    output logic [14:0] bmp_b_addr,
    input  logic  [7:0] bmp_b_q,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o
);

logic [15:0] cpu_a;
logic  [3:0] bank;
wire  [15:0] romh_a = cpu_a - 16'hA000;

assign rom0_a = (cpu_a[15:13] == 3'b111) ? {2'b10, cpu_a[12:0]} : {1'b0, romh_a[13:0]};
assign rom1_a = 14'd0;
assign rom2_a = ~bank[3] ? {1'b0, bank[2:0], cpu_a[11:0]} : {2'b10, bank[1:0], cpu_a[11:0]};

logic [14:0] blt_ra;
assign blt_rom_a = blt_ra;

logic [4:0] div = 5'd0;
always_ff @(posedge clk) div <= div + 5'd1;

assign ce_pix = (div[2:0] == 3'd7);

logic blt_busy;
logic blt_hold = 1'b0;
always_ff @(posedge clk) if (div == 5'd0) blt_hold <= blt_busy;

wire   fall_q = (div == 5'd23) & ~pause & ~blt_hold;
wire   fall_e = (div == 5'd31) & ~pause & ~blt_hold;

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
logic [6:0] wd_cnt = 7'd0;
wire        wd_edge = juno ? !raw_vblank && wd_vb : raw_vblank && !wd_vb;
always_ff @(posedge clk) begin
    if (ce_pix) wd_vb <= raw_vblank;
    if (reset || wd_kick)                    wd_cnt <= 7'd0;
    else if (ce_pix && wd_edge && !pause)    wd_cnt <= (wd_cnt == (juno ? 7'd15 : 7'd71)) ? 7'd0 : wd_cnt + 7'd1;
end
wire wd_rst  = juno ? wd_cnt[3] : wd_cnt[6];
wire cpu_rst = reset | wd_rst;
wire raw_hs     = ~((hcnt >= hs_on) && (hcnt < hs_on + 9'd32));
wire raw_vs     = (vs_dist >= 10'd3);

logic [7:0] mainlatch = 8'h00;
wire fx = (juno ? mainlatch[4] : mainlatch[6]) ^ crt_flip;
wire fy = (juno ? mainlatch[5] : mainlatch[7]) ^ crt_flip;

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
wire  op_fetch = juno && ((lic_q && cpu_a[15:4] != 12'hFFF) || pfx_q);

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

wire tk_pal  = cpu_a[15:8] == 8'h80;
wire tk_scrl = cpu_a[15:4] == 12'h810;
wire tk_in   = cpu_a[15:8] == 8'h81 && cpu_a[7:5] != 3'd0;
wire tk_ltch = cpu_a[15:8] == 8'h82;
wire tk_bank = cpu_a[15:8] == 8'h83;
wire tk_snd  = cpu_a[15:8] == 8'h86;
wire tk_slat = cpu_a[15:8] == 8'h87;
wire tk_ram  = cpu_a[15:11] == 5'b1000_1;

wire jf_pal  = cpu_a[15:4] == 12'h800;
wire jf_in   = cpu_a[15:6] == 10'h200 && (cpu_a[5:2] == 4'd4 || cpu_a[5:4] == 2'b10);
wire jf_ltch = cpu_a[15:3] == 13'h1006;
wire jf_snd  = cpu_a[15:4] == 12'h804;
wire jf_slat = cpu_a[15:4] == 12'h805;
wire jf_bank = cpu_a[15:4] == 12'h806;
wire jf_blit = cpu_a[15:4] == 12'h807;
wire jf_ram  = cpu_a[15:12] == 4'h8 && cpu_a[11:8] != 4'h0;

wire cs_vram = ~cpu_a[15];
wire cs_pal  = juno ? jf_pal  : tk_pal;
wire cs_scrl = ~juno & tk_scrl;
wire cs_in   = juno ? jf_in   : tk_in;
wire cs_ltch = juno ? jf_ltch : tk_ltch;
wire cs_bank = juno ? jf_bank : tk_bank;
wire cs_snd  = juno ? jf_snd  : tk_snd;
wire cs_slat = juno ? jf_slat : tk_slat;
wire cs_blit = juno & jf_blit;
wire cs_ram  = juno ? jf_ram  : tk_ram;
wire cs_brom = cpu_a[15:12] == 4'h9;

assign wd_kick  = fall_e && (juno ? cpu_a[15:2] == 14'h2007 : cpu_a[15:4] == 12'h812);
assign wd_reset = wd_rst;
wire cs_rom  = cpu_a >= 16'hA000;

wire wr = fall_e & ~cpu_rw;

logic [14:0] vram_va, blt_va;
logic  [7:0] vram_cpu_d, vram_vd, blt_wd;
logic        blt_we;
assign bmp_a_addr = blt_busy ? blt_va : cpu_a[14:0];
assign bmp_a_d    = blt_busy ? blt_wd : cpu_do;
assign bmp_a_we   = blt_busy ? blt_we : cs_vram & wr;
assign vram_cpu_d = bmp_a_q;
assign bmp_b_addr = vram_va;
assign vram_vd    = bmp_b_q;

logic [7:0] ram_cpu_d;
wire        hs_cs = hs_address[15:12] == 4'h8;
wire [11:0] ram_work_aa = cpu_a[11:0];
assign pr_i[0].a_addr = {4'd0, ram_work_aa};
assign pr_i[0].a_d    = cpu_do;
assign pr_i[0].a_we   = cs_ram & wr;
assign ram_cpu_d = pr_o[0].a_q;
wire [11:0] ram_work_ba = hs_address[11:0];
assign pr_i[0].b_addr = {4'd0, ram_work_ba};
assign pr_i[0].b_d    = hs_data_in;
assign pr_i[0].b_we   = hs_cs & hs_write;
assign hs_data_out = pr_o[0].b_q;

logic [7:0] pal[16];
logic [7:0] scroll = 8'd0;

logic [7:0] in_d;
always_comb begin
    if (juno)
        case (cpu_a[5:2])
            4'd4:    in_d = dsw1;
            4'd8:    in_d = in0;
            4'd9:    in_d = in1;
            4'd10:   in_d = in2;
            4'd11:   in_d = dsw0;
            default: in_d = 8'hFF;
        endcase
    else
        case (cpu_a[7:5])
            3'd3:    in_d = dsw1;
            3'd4:    in_d = in0;
            3'd5:    in_d = in1;
            3'd6:    in_d = in2;
            3'd7:    in_d = dsw0;
            default: in_d = 8'hFF;
        endcase
end

wire [7:0] brom_d = (~bank[3] || (juno ? bank[2] == 1'b0 : bank[2:0] == 3'd0)) ? rom2_d : 8'h00;

always_comb begin
    if      (cs_vram) bus_d = vram_cpu_d;
    else if (cs_pal)  bus_d = pal[cpu_a[3:0]];
    else if (cs_scrl) bus_d = scroll;
    else if (cs_in)   bus_d = in_d;
    else if (cs_ram)  bus_d = ram_cpu_d;
    else if (cs_brom) bus_d = brom_d;
    else if (cs_rom)  bus_d = rom0_d;
    else              bus_d = 8'hFF;
end

logic [7:0] sound_latch = 8'h00;
logic [5:0] snd_pulse = 6'd0;
logic       snd_trig = 1'b0;
logic [7:0] blt_reg[4];
logic       blt_go;

always_ff @(posedge clk) begin
    if (snd_pulse != 6'd0) snd_pulse <= snd_pulse - 6'd1;
    blt_go <= 1'b0;
    if (cpu_rst) begin
        mainlatch <= 8'h00;
        bank      <= 4'd0;
        snd_pulse <= 6'd0;
        snd_trig  <= 1'b0;
        blt_reg   <= '{8'h00, 8'h00, 8'h00, 8'h00};
    end else if (wr) begin
        if (cs_pal)  pal[cpu_a[3:0]] <= cpu_do;
        if (cs_scrl) scroll <= cpu_do;
        if (cs_ltch) mainlatch[cpu_a[2:0]] <= cpu_do[0];
        if (cs_bank) bank <= cpu_do[3:0];
        if (cs_slat) sound_latch <= cpu_do;
        if (cs_snd)  begin snd_pulse <= 6'd63; snd_trig <= cpu_do[0]; end
        if (cs_blit) begin
            blt_reg[cpu_a[1:0]] <= cpu_do;
            blt_go <= cpu_a[1:0] == 2'd3;
        end
    end
end

logic [15:0] blt_src, blt_dst;
logic        blt_copy;
logic  [7:0] blt_cnt;
logic  [1:0] blt_st = 2'd0;
logic        blt_srcodd, blt_dstodd;
logic        blt_oob;

assign blt_busy = blt_st != 2'd0 || blt_go || blt_we;

wire [7:0] blt_rom = blt_oob ? 8'h00 : blt_rom_d;
wire [3:0] blt_nib = blt_srcodd ? blt_rom[3:0] : blt_rom[7:4];
wire [3:0] blt_out = blt_copy ? blt_nib : 4'd0;

always_ff @(posedge clk) begin
    blt_we <= 1'b0;
    if (cpu_rst)
        blt_st <= 2'd0;
    else case (blt_st)
        2'd0: if (blt_go) begin
            blt_src  <= {blt_reg[2], blt_reg[3]} & 16'hFFFC;
            blt_dst  <= {blt_reg[0], blt_reg[1]};
            blt_copy <= blt_reg[3][0];
            blt_cnt  <= 8'd0;
            blt_st   <= 2'd1;
        end
        2'd1: begin
            blt_ra     <= blt_src[15:1];
            blt_oob    <= blt_src[15:1] >= 15'h6000;
            blt_srcodd <= blt_src[0];
            blt_va     <= blt_dst[15:1];
            blt_dstodd <= blt_dst[0];
            blt_st     <= 2'd2;
        end
        2'd2: blt_st <= 2'd3;
        2'd3: begin
            if (blt_nib != 4'd0) begin
                blt_wd <= blt_dstodd ? {blt_out, vram_cpu_d[3:0]} : {vram_cpu_d[7:4], blt_out};
                blt_we <= 1'b1;
            end
            blt_src <= blt_src + 16'd1;
            blt_dst <= blt_dst + ((blt_cnt[3:0] == 4'd15) ? 16'd241 : 16'd1);
            blt_cnt <= blt_cnt + 8'd1;
            blt_st  <= (blt_cnt == 8'd255) ? 2'd0 : 2'd1;
        end
    endcase
end

logic irq_toggle = 1'b0;
wire  vblank_start = ce_pix && hcnt == 9'd128 && vcnt == 9'd496;
always_ff @(posedge clk) begin
    if (cpu_rst) begin
        irq_toggle <= 1'b0;
        irq_ff     <= 1'b0;
    end else begin
        if (vblank_start) begin
            irq_toggle <= ~irq_toggle;
            if (~irq_toggle && mainlatch[0]) irq_ff <= 1'b1;
        end
        if (!mainlatch[0]) irq_ff <= 1'b0;
    end
end

wire [7:0] effx = hcnt[7:0] ^ {8{fx}};
wire [7:0] effy = (vcnt[7:0] ^ {8{fy}}) + ((effx < 8'd192 && !juno) ? scroll : 8'd0);

logic       nib_hi;
logic [3:0] pix1;
logic       hb0, vb0, hs0, vs0, hb1, vb1, hs1, vs1;
logic [5:0] star1;
logic       star_on1;

wire        star_on;
wire  [1:0] star_r, star_g, star_b;

always_ff @(posedge clk) begin
    if (ce_pix) begin
        vram_va <= {effy, effx[7:1]};
        nib_hi  <= effx[0];
        hb0 <= raw_hblank; vb0 <= raw_vblank; hs0 <= raw_hs; vs0 <= raw_vs;
        pix1     <= nib_hi ? vram_vd[7:4] : vram_vd[3:0];
        star_on1 <= star_on;
        star1    <= {star_r, star_g, star_b};
        hb1 <= hb0; vb1 <= vb0; hs1 <= hs0; vs1 <= vs0;
    end
end

assign k084_0_i.reset        = ~reset;
assign k084_0_i.cen_6m       = ce_pix;
assign k084_0_i.hblank       = raw_hblank;
assign k084_0_i.vblank       = raw_vblank;
assign k084_0_i.blank        = raw_hblank | raw_vblank;
assign k084_0_i.aux_en       = 1'b1;
assign k084_0_i.stars_en     = ~juno & mainlatch[4];
assign k084_0_i.hff          = fx;
assign k084_0_i.h8q          = ~(hcnt[3] ^ fx);
assign k084_0_i.v1           = vcnt[0];
assign k084_0_i.v2           = vcnt[1];
assign k084_0_i.hpos_hi      = hcnt[7:6];
assign k084_0_i.wd_kick      = 1'b0;
assign k084_0_i.bootleg_mode = 1'b0;
assign star_r = k084_0_o.star_r;
assign star_g = k084_0_o.star_g;
assign star_b = k084_0_o.star_b;
assign star_on = k084_0_o.star_on;

function automatic [7:0] dac3(input [2:0] b);
    case (b)
        3'd0: dac3 = 8'd0;   3'd1: dac3 = 8'd29;  3'd2: dac3 = 8'd62;  3'd3: dac3 = 8'd91;
        3'd4: dac3 = 8'd133; 3'd5: dac3 = 8'd162; 3'd6: dac3 = 8'd195; default: dac3 = 8'd224;
    endcase
endfunction

function automatic [7:0] dac2(input [1:0] b);
    case (b)
        2'd0: dac2 = 8'd0; 2'd1: dac2 = 8'd69; 2'd2: dac2 = 8'd148; default: dac2 = 8'd217;
    endcase
endfunction

function automatic [7:0] star_lvl(input [1:0] s);
    case (s)
        2'd0: star_lvl = 8'd0; 2'd1: star_lvl = 8'd194; 2'd2: star_lvl = 8'd214; default: star_lvl = 8'd255;
    endcase
endfunction

wire [7:0] pcol = pal[pix1];

always_ff @(posedge clk) begin
    if (ce_pix) begin
        video_hblank <= hb1;
        video_vblank <= vb1;
        video_hs     <= hs1;
        video_vs     <= vs1;
        if (hb1 | vb1) begin
            video_r <= 8'd0;
            video_g <= 8'd0;
            video_b <= 8'd0;
        end else if (star_on1 && pix1 == 4'd0) begin
            video_r <= star_lvl(star1[5:4]);
            video_g <= star_lvl(star1[3:2]);
            video_b <= star_lvl(star1[1:0]);
        end else begin
            video_r <= dac3(pcol[2:0]);
            video_g <= dac3(pcol[5:3]);
            video_b <= dac2(pcol[7:6]);
        end
    end
end

assign snd_latch = sound_latch;
assign snd_irq   = juno ? snd_trig : snd_pulse != 6'd0;
assign snd_mute  = juno ? mainlatch[3] : mainlatch[5];

assign pr_i[1] = '0;
assign pr_i[2] = '0;
assign pr_i[3] = '0;
assign pr_i[4] = '0;
assign pr_i[5] = '0;
assign pr_i[6] = '0;
assign pr_i[7] = '0;
assign pr_i[8] = '0;

endmodule
