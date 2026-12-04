//  Based on MAME gyruss.cpp (Nicola Salmoria, Couriersud, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module gyruss_sound
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,

    output logic [15:0] z80_rom_a,
    input  logic  [7:0] z80_rom_d,
    output logic [13:0] mcu_rom_a,
    input  logic  [7:0] mcu_rom_d,

    input  logic  [7:0] latch,
    input  logic        irq_trig,

    output chip_pool_pkg::z80r_i_t   z80_1_i,
    input  chip_pool_pkg::z80r_o_t   z80_1_o,
    output chip_pool_pkg::ay8910_i_t [4:0] ay_i,
    input  chip_pool_pkg::ay8910_o_t [4:0] ay_o,
    output chip_pool_pkg::mcs48_i_t mcs48_0_i,
    input  chip_pool_pkg::mcs48_o_t mcs48_0_o,
    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o
);

logic [25:0] acc = 26'd0;
logic        ce_snd = 1'b0;
always_ff @(posedge clk) begin
    if (acc >= 26'd49152000 - 26'd3579545) begin
        acc    <= acc + 26'd3579545 - 26'd49152000;
        ce_snd <= 1'b1;
    end else begin
        acc    <= acc + 26'd3579545;
        ce_snd <= 1'b0;
    end
end

logic ay_ph = 1'b0;
always_ff @(posedge clk) if (ce_snd) ay_ph <= ~ay_ph;

wire cpu_ce = ce_snd & ~pause;
wire ay_ce  = ce_snd & ay_ph & ~pause;

logic [15:0] acc8 = 16'd0;
logic        ce_8m = 1'b0;
always_ff @(posedge clk) begin
    if (acc8 >= 16'd49152 - 16'd8000) begin
        acc8  <= acc8 + 16'd8000 - 16'd49152;
        ce_8m <= ~pause;
    end else begin
        acc8  <= acc8 + 16'd8000;
        ce_8m <= 1'b0;
    end
end

logic [15:0] a;
logic  [7:0] cpu_do, cpu_di;
logic        m1_n, mreq_n, iorq_n, rd_n, wr_n, rfsh_n;
logic        irq_ff = 1'b0;

assign z80_1_i.reset_n = ~reset;
assign z80_1_i.ce    = cpu_ce;
assign z80_1_i.int_n = ~irq_ff;
assign z80_1_i.nmi_n = 1'b1;
assign z80_1_i.di    = cpu_di;
assign a = z80_1_o.a;
assign cpu_do = z80_1_o.dout;
assign m1_n = z80_1_o.m1_n;
assign mreq_n = z80_1_o.mreq_n;
assign iorq_n = z80_1_o.iorq_n;
assign rd_n = z80_1_o.rd_n;
assign wr_n = z80_1_o.wr_n;
assign rfsh_n = z80_1_o.rfsh_n;

logic trig_d = 1'b0;
always_ff @(posedge clk) begin
    trig_d <= irq_trig;
    if (reset)                     irq_ff <= 1'b0;
    else if (irq_trig & ~trig_d)   irq_ff <= 1'b1;
    else if (~m1_n & ~iorq_n)      irq_ff <= 1'b0;
end

wire mem    = ~mreq_n & rfsh_n;
wire io     = ~iorq_n & m1_n;
wire cs_rom = mem && a[15:13] < 3'd3;
wire cs_ram = mem && a[15:10] == 6'b0110_00;
wire cs_lat = mem && a[15:12] == 4'h8;

assign z80_rom_a = {1'b1, a[14:0]};

logic [7:0] ram_d;
wire [9:0] ram_aa = a[9:0];
assign pr_i[8].a_addr = {6'd0, ram_aa};
assign pr_i[8].a_d    = cpu_do;
assign pr_i[8].a_we   = cs_ram & ~wr_n;
assign ram_d = pr_o[8].a_q;
assign pr_i[8].b_addr = 16'd0;
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

wire [2:0] io_sel = a[4:2];

logic [9:0] tdiv = 10'd0;
logic [3:0] tseq = 4'd0;
always_ff @(posedge clk) begin
    if (cpu_ce) begin
        tdiv <= tdiv + 10'd1;
        if (tdiv == 10'd1023) tseq <= (tseq == 4'd9) ? 4'd0 : tseq + 4'd1;
    end
end

logic [7:0] timer;
always_comb begin
    case (tseq)
        4'd0: timer = 8'h00;  4'd1: timer = 8'h01;  4'd2: timer = 8'h02;  4'd3: timer = 8'h03;
        4'd4: timer = 8'h04;  4'd5: timer = 8'h09;  4'd6: timer = 8'h0A;  4'd7: timer = 8'h0B;
        4'd8: timer = 8'h0A;  default: timer = 8'h0D;
    endcase
end

// Gyruss output stage: each AY channel drives a 3.3 kOhm load (netlist), so the 16 volume steps map onto the loaded curve
// below (0..255, 255 = volume 15; the AY8910_DISCRETE_OUTPUT table with its volume-0 level removed), selected by the chip's raw ch_idx.
function automatic [7:0] ay_load(input [4:0] idx);
    case (idx)
        5'd0: ay_load = 8'd0;     5'd1: ay_load = 8'd5;     5'd2: ay_load = 8'd7;     5'd3: ay_load = 8'd9;
        5'd4: ay_load = 8'd12;    5'd5: ay_load = 8'd16;    5'd6: ay_load = 8'd22;    5'd7: ay_load = 8'd35;
        5'd8: ay_load = 8'd42;    5'd9: ay_load = 8'd67;    5'd10: ay_load = 8'd89;   5'd11: ay_load = 8'd114;
        5'd12: ay_load = 8'd146;  5'd13: ay_load = 8'd176;  5'd14: ay_load = 8'd217;  5'd15: ay_load = 8'd255;
        default: ay_load = 8'd0;
    endcase
endfunction

logic [7:0] ay_do[5];
logic [7:0] ay_a[5], ay_b[5], ay_c[5];
logic [7:0] ay1_pb, ay2_pb;

genvar gi;
generate
    for (gi = 0; gi < 5; gi = gi + 1) begin : g_ay
        wire cs = io && io_sel == gi;
        assign ay_i[gi].rst    = reset;
        assign ay_i[gi].ce     = ay_ce;
        assign ay_i[gi].sel    = 1'b1;
        assign ay_i[gi].bc2    = 1'b1;
        assign ay_i[gi].bdir   = cs & ~wr_n;
        assign ay_i[gi].bc1    = cs & ((~wr_n & ~a[1]) | ~rd_n);
        assign ay_i[gi].din    = cpu_do;
        assign ay_i[gi].ioa_in = (gi == 2) ? timer : 8'hFF;
        assign ay_i[gi].iob_in = 8'hFF;
        assign ay_i[gi].ym = 1'b0;
        assign ay_do[gi] = ay_o[gi].dout;
        logic [7:0] la = 8'd0, lb = 8'd0, lc = 8'd0;
        always_ff @(posedge clk) begin
            la <= ay_load(ay_o[gi].ch_idx[4:0]);
            lb <= ay_load(ay_o[gi].ch_idx[9:5]);
            lc <= ay_load(ay_o[gi].ch_idx[14:10]);
        end
        assign ay_a[gi]  = la;
        assign ay_b[gi]  = lb;
        assign ay_c[gi]  = lc;
    end
endgenerate

assign ay1_pb = ay_o[0].iob_out;
assign ay2_pb = ay_o[1].iob_out;

always_comb begin
    if      (cs_rom)                                cpu_di = z80_rom_d;
    else if (cs_ram)                                cpu_di = ram_d;
    else if (cs_lat)                                cpu_di = latch;
    else if (io && io_sel < 3'd5 && a[1:0] == 2'd1) cpu_di = ay_do[io_sel];
    else                                            cpu_di = 8'hFF;
end

logic [7:0] latch2 = 8'h00;
logic       mcu_irq = 1'b0;
logic [7:0] mcu_p1, mcu_p2;
logic [11:0] mcu_pa;
logic       wr_d = 1'b0;

always_ff @(posedge clk) begin
    wr_d <= ~wr_n;
    if (reset) begin
        latch2  <= 8'h00;
        mcu_irq <= 1'b0;
    end else begin
        if (io && ~wr_n && ~wr_d && io_sel == 3'd6) latch2 <= cpu_do;
        if (~mcu_p2[7])                                    mcu_irq <= 1'b0;
        else if (io && ~wr_n && ~wr_d && io_sel == 3'd5)   mcu_irq <= 1'b1;
    end
end

assign mcu_rom_a = {2'b10, mcu_pa};

assign mcs48_0_i.xtal_en = ce_8m;
assign mcs48_0_i.int_n   = ~mcu_irq;
assign mcs48_0_i.db      = latch2;
assign mcs48_0_i.pmem_d  = mcu_rom_d;
assign mcu_p1 = mcs48_0_o.p1;
assign mcu_p2 = mcs48_0_o.p2;
assign mcu_pa = mcs48_0_o.pmem_a;

function automatic [15:0] flt_k(input [1:0] s);
    case (s)
        2'd1:    flt_k = 16'd7371;
        2'd2:    flt_k = 16'd1649;
        2'd3:    flt_k = 16'd1362;
        default: flt_k = 16'd0;
    endcase
endfunction

logic [3:0] fdiv = 4'd0;
logic       f_ce = 1'b0;
always_ff @(posedge clk) begin
    f_ce <= 1'b0;
    if (ce_snd) begin
        fdiv <= fdiv + 4'd1;
        f_ce <= (fdiv == 4'd15);
    end
end

logic [23:0] ch_mem[6];
logic  [2:0] fch = 3'd6;
logic  [7:0] f_in;
logic  [1:0] f_sel;

always_comb begin
    case (fch)
        3'd0: begin f_in = ay_a[0]; f_sel = ay1_pb[1:0]; end
        3'd1: begin f_in = ay_b[0]; f_sel = ay1_pb[3:2]; end
        3'd2: begin f_in = ay_c[0]; f_sel = ay1_pb[5:4]; end
        3'd3: begin f_in = ay_a[1]; f_sel = ay2_pb[1:0]; end
        3'd4: begin f_in = ay_b[1]; f_sel = ay2_pb[3:2]; end
        default: begin f_in = ay_c[1]; f_sel = ay2_pb[5:4]; end
    endcase
end

wire        [23:0] f_mem  = ch_mem[(fch > 3'd5) ? 3'd5 : fch];
wire signed [24:0] f_diff = $signed({1'b0, f_in, 16'd0}) - $signed({1'b0, f_mem});
wire signed [41:0] f_prod = f_diff * $signed({1'b0, flt_k(f_sel)});
wire        [23:0] f_next = f_mem + f_prod[39:16];

always_ff @(posedge clk) begin
    if (f_ce) fch <= 3'd0;
    else if (fch != 3'd6) begin
        ch_mem[fch] <= (f_sel == 2'd0) ? {f_in, 16'd0} : f_next;
        fch <= fch + 3'd1;
    end
end

function automatic [9:0] sum3(input [7:0] x, input [7:0] y, input [7:0] z);
    sum3 = {2'b00, x} + {2'b00, y} + {2'b00, z};
endfunction

logic [12:0] mix_r, mix_l;
always_ff @(posedge clk) begin
    mix_r <= {3'd0, sum3(ch_mem[0][23:16], ch_mem[1][23:16], ch_mem[2][23:16])} +
             {3'd0, sum3(ay_a[2], ay_b[2], ay_c[2])} + {3'd0, sum3(ay_a[3], ay_b[3], ay_c[3])};
    mix_l <= {3'd0, sum3(ch_mem[3][23:16], ch_mem[4][23:16], ch_mem[5][23:16])} +
             {3'd0, sum3(ay_a[4], ay_b[4], ay_c[4])} + 13'd2 * {5'd0, mcu_p1};
end

function automatic signed [15:0] sat16(input signed [24:0] v);
    sat16 = v > 25'sd32767 ? 16'sd32767 : v < -25'sd32768 ? -16'sd32768 : v[15:0];
endfunction

genvar si;
generate
    for (si = 0; si < 2; si = si + 1) begin : g_out
        logic [28:0] lpa = 29'd0, lpb = 29'd0, dc = 29'd0;
        wire  [12:0] mix_in = (si == 0) ? mix_r : mix_l;
        wire signed [29:0] da = $signed({1'b0, mix_in, 16'd0}) - $signed({1'b0, lpa});
        wire signed [29:0] db = $signed({1'b0, lpa}) - $signed({1'b0, lpb});
        wire signed [29:0] dd = $signed({1'b0, lpb}) - $signed({1'b0, dc});
        wire signed [29:0] ds = dd >>> 14;
        wire signed [46:0] pa = da * $signed(17'sd13188);
        wire signed [46:0] pb = db * $signed(17'sd22531);
        always_ff @(posedge clk) if (f_ce) begin
            lpa <= lpa + pa[44:16];
            lpb <= lpb + pb[44:16];
            dc  <= dc + ds[28:0];
        end
        wire signed [22:0] ac = $signed({2'b00, lpb[28:8]}) - $signed({2'b00, dc[28:8]});
        wire signed [29:0] am = ac * $signed(5'sd9);
        // signed wire: arithmetic shift
        wire signed [29:0] gs = am >>> 6;
        wire signed [24:0] g  = gs[24:0];
        if (si == 0) begin : g_r assign audio_r = sat16(g); end
        else         begin : g_l assign audio_l = sat16(g); end
    end
endgenerate

assign pr_i[0] = '0;
assign pr_i[1] = '0;
assign pr_i[2] = '0;
assign pr_i[3] = '0;
assign pr_i[4] = '0;
assign pr_i[5] = '0;
assign pr_i[6] = '0;
assign pr_i[7] = '0;

endmodule
