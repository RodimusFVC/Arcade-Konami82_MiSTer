//  Based on MAME junofrst.cpp (Chris Hardy, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module junofrst_sound
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,

    output logic [11:0] rom3_a,
    input  logic  [7:0] rom3_d,
    output logic [11:0] mcu_rom_a,
    input  logic  [7:0] mcu_rom_d,

    input  logic  [7:0] latch,
    input  logic        irq_trig,
    input  logic        mute,

    output chip_pool_pkg::z80r_i_t   z80_1_i,
    input  chip_pool_pkg::z80r_o_t   z80_1_o,
    output chip_pool_pkg::ay8910_i_t [0:0] ay_i,
    input  chip_pool_pkg::ay8910_o_t [0:0] ay_o,
    output chip_pool_pkg::mcs48_i_t mcs48_0_i,
    input  chip_pool_pkg::mcs48_o_t mcs48_0_o,
    output logic signed [15:0] audio,

    output ram_pool_pkg::pram_i_t [8:0] pr_i,
    input  ram_pool_pkg::pram_o_t [8:0] pr_o
);

logic [25:0] acc = 26'd0;
logic        ce_snd = 1'b0;
always_ff @(posedge clk) begin
    if (acc >= 26'd49152000 - 26'd1789773) begin
        acc    <= acc + 26'd1789773 - 26'd49152000;
        ce_snd <= 1'b1;
    end else begin
        acc    <= acc + 26'd1789773;
        ce_snd <= 1'b0;
    end
end

wire cpu_ce = ce_snd & ~pause;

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

wire mem     = ~mreq_n & rfsh_n;
wire cs_rom  = mem && a[15:12] == 4'h0;
wire cs_ram  = mem && a[15:10] == 6'b0010_00;
wire cs_lat  = mem && a[15:12] == 4'h3;
wire cs_ay   = mem && a[15:12] == 4'h4;
wire cs_lat2 = mem && a[15:12] == 4'h5;
wire cs_mirq = mem && a[15:12] == 4'h6;

logic [7:0] ram_d;
wire  [7:0] rom_d = rom3_d;
assign      rom3_a = a[11:0];

wire [9:0] ram_aa = a[9:0];
assign pr_i[8].a_addr = {6'd0, ram_aa};
assign pr_i[8].a_d    = cpu_do;
assign pr_i[8].a_we   = cs_ram & ~wr_n;
assign ram_d = pr_o[8].a_q;
assign pr_i[8].b_addr = 16'd0;
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

logic [12:0] tdiv = 13'd0;
always_ff @(posedge clk) if (cpu_ce) tdiv <= tdiv + 13'd1;

logic [2:0] mcu_status;

wire ay_bdir = cs_ay & ~wr_n;
wire ay_bc1  = cs_ay & ((~wr_n & ~a[1]) | ~rd_n);

logic [7:0] ay_do, ay_pb;
logic [7:0] ay_a, ay_b, ay_c;

// Channel level for the filter stage: the chip's legacy-curve value (-4096..12288, 32768 = 1.0) with its idle level removed,
// 0..255 (volume 15 = 256, clamped).
function automatic [7:0] ay_lvl(input signed [15:0] cv);
    logic [15:0] u;
    begin
        u = cv + 16'sd4096;
        ay_lvl = u[14] ? 8'd255 : u[13:6];
    end
endfunction

assign ay_i[0].rst    = reset;
assign ay_i[0].ce     = cpu_ce;
assign ay_i[0].sel    = 1'b1;
assign ay_i[0].bc2    = 1'b1;
assign ay_i[0].bdir   = ay_bdir;
assign ay_i[0].bc1    = ay_bc1;
assign ay_i[0].din    = cpu_do;
assign ay_i[0].ioa_in = {tdiv[12:9], 1'b1, mcu_status};
assign ay_i[0].iob_in = 8'hFF;
assign ay_i[0].ym = 1'b0;
assign ay_do = ay_o[0].dout;
assign ay_a = ay_lvl(ay_o[0].ch_val[15:0]);
assign ay_b = ay_lvl(ay_o[0].ch_val[31:16]);
assign ay_c = ay_lvl(ay_o[0].ch_val[47:32]);
assign ay_pb = ay_o[0].iob_out;

always_comb begin
    if      (cs_rom)       cpu_di = rom_d;
    else if (cs_ram)       cpu_di = ram_d;
    else if (cs_lat)       cpu_di = latch;
    else if (cs_ay & a[0]) cpu_di = ay_do;
    else                   cpu_di = 8'hFF;
end

logic [7:0] latch2 = 8'h00;
logic       mcu_irq = 1'b0;
logic [7:0] mcu_p1, mcu_p2;
logic [11:0] mcu_pa;
logic       mcu_rd_n;
logic       wr_d = 1'b0;

always_ff @(posedge clk) begin
    wr_d <= ~wr_n;
    if (reset) begin
        latch2  <= 8'h00;
        mcu_irq <= 1'b0;
    end else begin
        if (~wr_n & ~wr_d & cs_lat2) latch2 <= cpu_do;
        if (~mcu_p2[7])                    mcu_irq <= 1'b0;
        else if (~wr_n & ~wr_d & cs_mirq)  mcu_irq <= 1'b1;
    end
end

assign mcu_status = mcu_p2[6:4];

assign mcu_rom_a = mcu_pa;

assign mcs48_0_i.xtal_en = ce_8m;
assign mcs48_0_i.int_n   = ~mcu_irq;
assign mcs48_0_i.db      = latch2;
assign mcs48_0_i.pmem_d  = mcu_rom_d;
assign mcu_p1 = mcs48_0_o.p1;
assign mcu_p2 = mcs48_0_o.p2;
assign mcu_pa = mcs48_0_o.pmem_a;
assign mcu_rd_n = mcs48_0_o.rd_n;

function automatic [15:0] flt_k(input [1:0] s);
    case (s)
        2'd1:    flt_k = 16'd7161;
        2'd2:    flt_k = 16'd1600;
        2'd3:    flt_k = 16'd1321;
        default: flt_k = 16'd0;
    endcase
endfunction

logic [2:0] fdiv = 3'd0;
logic       f_ce = 1'b0;
always_ff @(posedge clk) begin
    f_ce <= 1'b0;
    if (ce_snd) begin
        fdiv <= fdiv + 3'd1;
        f_ce <= (fdiv == 3'd7);
    end
end

logic [23:0] ch_mem[3];
logic  [1:0] fch = 2'd3;
logic  [7:0] f_in;
logic  [1:0] f_sel;

always_comb begin
    case (fch)
        2'd0:    begin f_in = ay_a; f_sel = ay_pb[1:0]; end
        2'd1:    begin f_in = ay_b; f_sel = ay_pb[3:2]; end
        default: begin f_in = ay_c; f_sel = ay_pb[5:4]; end
    endcase
end

wire        [23:0] f_mem  = ch_mem[(fch > 2'd2) ? 2'd2 : fch];
wire signed [24:0] f_diff = $signed({1'b0, f_in, 16'd0}) - $signed({1'b0, f_mem});
wire signed [41:0] f_prod = f_diff * $signed({1'b0, flt_k(f_sel)});
wire        [23:0] f_next = f_mem + f_prod[39:16];

always_ff @(posedge clk) begin
    if (f_ce) fch <= 2'd0;
    else if (fch != 2'd3) begin
        ch_mem[fch] <= (f_sel == 2'd0) ? {f_in, 16'd0} : f_next;
        fch <= fch + 2'd1;
    end
end

localparam [12:0] AY_K = 13'd2;     // AY channel level weight (0.30 route level)
logic [12:0] mix;
always_ff @(posedge clk)
    mix <= AY_K * ({5'd0, ch_mem[0][23:16]} + {5'd0, ch_mem[1][23:16]} + {5'd0, ch_mem[2][23:16]}) +
           13'd6 * {5'd0, mcu_p1};

// In play AY channel C runs at tone period 0 (111.9 kHz carrier): the ~15 kHz low-pass keeps it from aliasing.
logic [28:0] lp1 = 29'd0, lp2 = 29'd0;
wire  signed [29:0] lp1_d = $signed({1'b0, mix, 16'd0}) - $signed({1'b0, lp1});
wire  signed [29:0] lp2_d = $signed({1'b0, lp1}) - $signed({1'b0, lp2});
wire  signed [46:0] lp1_p = lp1_d * $signed(17'sd22564);
wire  signed [46:0] lp2_p = lp2_d * $signed(17'sd22564);
always_ff @(posedge clk) if (f_ce) begin
    lp1 <= lp1 + lp1_p[44:16];
    lp2 <= lp2 + lp2_p[44:16];
end

logic [28:0] dc_avg = 29'd0;
wire  signed [29:0] dc_diff = $signed({1'b0, lp2}) - $signed({1'b0, dc_avg});
wire  signed [29:0] dc_step = dc_diff >>> 12;
always_ff @(posedge clk) if (f_ce) dc_avg <= dc_avg + dc_step[28:0];

wire signed [22:0] ac      = $signed({2'b00, lp2[28:8]}) - $signed({2'b00, dc_avg[28:8]});
wire signed [32:0] ac_g    = ac * $signed(11'sd683);
wire signed [18:0] ac_s    = ac_g[32:14];
assign audio = mute ? 16'sd0 : ac_s > 19'sd32767 ? 16'sd32767 : ac_s < -19'sd32768 ? -16'sd32768 : ac_s[15:0];

assign pr_i[0] = '0;
assign pr_i[1] = '0;
assign pr_i[2] = '0;
assign pr_i[3] = '0;
assign pr_i[4] = '0;
assign pr_i[5] = '0;
assign pr_i[6] = '0;
assign pr_i[7] = '0;

endmodule
