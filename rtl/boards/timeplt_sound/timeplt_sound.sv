//  Based on MAME timeplt_a.cpp (Nicola Salmoria, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module timeplt_sound
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic        loco,           // Loco-Motion memory map (Jungler board)

    output logic [12:0] rom_a,
    input  logic  [7:0] rom_q,

    input  logic  [7:0] latch,
    input  logic        irq_trig,
    input  logic        mute,

    input  logic        tc_en,
    output chip_pool_pkg::tc8830f_i_t tc8830f_0_i,
    input  chip_pool_pkg::tc8830f_o_t tc8830f_0_o,

    output chip_pool_pkg::z80r_i_t   z80_1_i,
    input  chip_pool_pkg::z80r_o_t   z80_1_o,
    output chip_pool_pkg::ay8910_i_t [1:0] ay_i,
    input  chip_pool_pkg::ay8910_o_t [1:0] ay_o,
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

// Time Pilot map: ROM 0000-2FFF, RAM 3000 (1K, mirrored to 3FFF), AY 4000-7FFF, filters 8000-FFFF.
// Loco-Motion map: ROM 0000-1FFF, RAM 2000 (1K, mirrored to 2FFF), filters 3000-3FFF, AY 4000-7FFF.
wire mem    = ~mreq_n & rfsh_n;
wire cs_rom = mem && (loco ? a[15:13] == 3'b000 : a[15:12] < 4'h3);
wire cs_ram = mem && (loco ? a[15:12] == 4'h2 : a[15:12] == 4'h3);
wire cs_ay1 = mem && a[15:13] == 3'b010;
wire cs_ay2 = mem && a[15:13] == 3'b011;
wire cs_flt = mem && (loco ? a[15:12] == 4'h3 : a[15]);

logic [7:0] rom_d, ram_d;
logic       rom_hi = 1'b0;
assign rom_a = a[12:0];
always @(posedge clk) rom_hi <= a[13];
assign rom_d = rom_hi ? 8'h00 : rom_q;

wire [9:0] ram_aa = a[9:0];
assign pr_i[8].a_addr = {6'd0, ram_aa};
assign pr_i[8].a_d    = cpu_do;
assign pr_i[8].a_we   = cs_ram & ~wr_n;
assign ram_d = pr_o[8].a_q;
assign pr_i[8].b_addr = 16'd0;
assign pr_i[8].b_d    = 8'd0;
assign pr_i[8].b_we   = 1'b0;

logic [8:0] tdiv = 9'd0;
logic [3:0] tseq = 4'd0;
always_ff @(posedge clk) begin
    if (cpu_ce) begin
        tdiv <= tdiv + 9'd1;
        if (tdiv == 9'd511) tseq <= (tseq == 4'd9) ? 4'd0 : tseq + 4'd1;
    end
end

logic [7:0] timer;
always_comb begin
    case (tseq)
        4'd0: timer = 8'h00;  4'd1: timer = 8'h10;  4'd2: timer = 8'h20;  4'd3: timer = 8'h30;
        4'd4: timer = 8'h40;  4'd5: timer = 8'h90;  4'd6: timer = 8'hA0;  4'd7: timer = 8'hB0;
        4'd8: timer = 8'hA0;  default: timer = 8'hD0;
    endcase
end

wire ay1_bdir = cs_ay1 & ~wr_n;
wire ay1_bc1  = cs_ay1 & ((~wr_n & a[12]) | (~rd_n & ~a[12]));
wire ay2_bdir = cs_ay2 & ~wr_n;
wire ay2_bc1  = cs_ay2 & ((~wr_n & a[12]) | (~rd_n & ~a[12]));

logic [7:0] ay1_do, ay2_do;
logic [7:0] ay1_a, ay1_b, ay1_c, ay2_a, ay2_b, ay2_c;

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
assign ay_i[0].bdir   = ay1_bdir;
assign ay_i[0].bc1    = ay1_bc1;
assign ay_i[0].din    = cpu_do;
assign ay_i[0].ioa_in = latch;
assign ay_i[0].iob_in = timer;
assign ay_i[0].ym = 1'b0;
assign ay1_do = ay_o[0].dout;
assign ay1_a = ay_lvl(ay_o[0].ch_val[15:0]);
assign ay1_b = ay_lvl(ay_o[0].ch_val[31:16]);
assign ay1_c = ay_lvl(ay_o[0].ch_val[47:32]);

assign ay_i[1].rst    = reset;
assign ay_i[1].ce     = cpu_ce;
assign ay_i[1].sel    = 1'b1;
assign ay_i[1].bc2    = 1'b1;
assign ay_i[1].bdir   = ay2_bdir;
assign ay_i[1].bc1    = ay2_bc1;
assign ay_i[1].din    = cpu_do;
assign ay_i[1].ioa_in = 8'hFF;
assign ay_i[1].iob_in = 8'hFF;
assign ay_i[1].ym = 1'b0;
assign ay2_do = ay_o[1].dout;
assign ay2_a = ay_lvl(ay_o[1].ch_val[15:0]);
assign ay2_b = ay_lvl(ay_o[1].ch_val[31:16]);
assign ay2_c = ay_lvl(ay_o[1].ch_val[47:32]);

always_comb begin
    if      (cs_rom)          cpu_di = rom_d;
    else if (cs_ram)          cpu_di = ram_d;
    else if (cs_ay1 & ~a[12]) cpu_di = ay1_do;
    else if (cs_ay2 & ~a[12]) cpu_di = ay2_do;
    else                      cpu_di = 8'hFF;
end

logic [3:0] ay2_reg = 4'd0;
logic [7:0] ay2_r7 = 8'd0, ay2_pa = 8'd0;
logic       ay2_wr_d = 1'b0;
logic       pa_wr = 1'b0;
logic [7:0] pa_val;
wire        ay2_wr = cs_ay2 & ~wr_n;

always_ff @(posedge clk) begin
    ay2_wr_d <= ay2_wr;
    pa_wr    <= 1'b0;
    if (reset) begin
        ay2_reg <= 4'd0; ay2_r7 <= 8'd0; ay2_pa <= 8'd0;
    end else if (ay2_wr && !ay2_wr_d) begin
        if (a[12]) ay2_reg <= cpu_do[3:0];
        else if (ay2_reg == 4'd14) begin
            ay2_pa <= cpu_do;
            if (ay2_r7[6]) begin pa_wr <= 1'b1; pa_val <= cpu_do; end
        end
        else if (ay2_reg == 4'd7) begin
            ay2_r7 <= cpu_do;
            if (cpu_do[6] != ay2_r7[6]) begin pa_wr <= 1'b1; pa_val <= cpu_do[6] ? ay2_pa : 8'hFF; end
        end
    end
end

logic signed [15:0] tc_out;
assign tc8830f_0_i.reset  = reset | ~tc_en;
assign tc8830f_0_i.pause  = pause;
assign tc8830f_0_i.p_wr   = tc_en & pa_wr & ~pa_val[6];
assign tc8830f_0_i.p_data = pa_val[3:0];
assign tc8830f_0_i.acl    = tc_en & pa_wr & ~pa_val[4];
assign tc_out = tc8830f_0_o.out;

logic [11:0] flt_sel = 12'd0;
logic        wr_d = 1'b0;
always_ff @(posedge clk) begin
    wr_d <= ~wr_n;
    if (reset)                     flt_sel <= 12'd0;
    else if (cs_flt & ~wr_n & ~wr_d) flt_sel <= a[11:0];
end

function automatic [15:0] flt_k(input [1:0] s);
    case (s)
        2'd1:    flt_k = 16'd1573;
        2'd2:    flt_k = 16'd7046;
        2'd3:    flt_k = 16'd1299;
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

logic [23:0] ch_mem[6];
logic  [2:0] fch = 3'd6;
logic  [7:0] f_in;
logic  [1:0] f_sel;

always_comb begin
    case (fch)
        3'd0: begin f_in = ay1_a; f_sel = flt_sel[7:6];   end
        3'd1: begin f_in = ay1_b; f_sel = flt_sel[9:8];   end
        3'd2: begin f_in = ay1_c; f_sel = flt_sel[11:10]; end
        3'd3: begin f_in = ay2_a; f_sel = flt_sel[1:0];   end
        3'd4: begin f_in = ay2_b; f_sel = flt_sel[3:2];   end
        default: begin f_in = ay2_c; f_sel = flt_sel[5:4]; end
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

logic [10:0] mix;
always_ff @(posedge clk)
    mix <= {3'd0, ch_mem[0][23:16]} + {3'd0, ch_mem[1][23:16]} + {3'd0, ch_mem[2][23:16]} +
           {3'd0, ch_mem[3][23:16]} + {3'd0, ch_mem[4][23:16]} + {3'd0, ch_mem[5][23:16]};

logic [26:0] dc_avg = 27'd0;
wire  signed [27:0] dc_diff = $signed({1'b0, mix, 16'd0}) - $signed({1'b0, dc_avg});
wire  signed [27:0] dc_step = dc_diff >>> 12;
always_ff @(posedge clk) if (f_ce) dc_avg <= dc_avg + dc_step[26:0];

wire signed [20:0] ay_ac    = $signed({2'b00, mix, 8'd0}) - $signed({2'b00, dc_avg[26:8]});
// AY gain (x/256 per channel-level unit): the 0.60 route level of a Time Pilot sound board; the Loco-Motion map boards
// (Jungler, Tactician, Loco-Motion) run at half of it, the Time Pilot '84 board at a quarter.
wire signed [9:0]  ay_k     = tc_en ? 10'sd10 : loco ? 10'sd19 : 10'sd38;
wire signed [30:0] ay_prod  = ay_ac * ay_k;
wire signed [19:0] ay_gain  = ay_prod[27:8];
wire signed [15:0] ay_audio = ay_gain > 20'sd32767 ? 16'sd32767 : ay_gain < -20'sd32768 ? -16'sd32768 : ay_gain[15:0];

// Each term in its own signed wire: one unsigned operand (a concatenation) makes the whole expression unsigned, >>> included.
wire signed [17:0] ay_ext = {{2{ay_audio[15]}}, ay_audio};
wire signed [17:0] tc_ext = {{2{tc_out[15]}}, tc_out};
wire signed [17:0] tc_sh  = tc_ext >>> 3;
wire signed [17:0] tc_mix = ay_ext + tc_sh;
wire signed [15:0] all_audio = tc_mix > 18'sd32767 ? 16'sd32767 : tc_mix < -18'sd32768 ? -16'sd32768 : tc_mix[15:0];

assign audio = mute ? 16'sd0 : all_audio;

assign pr_i[0] = '0;
assign pr_i[1] = '0;
assign pr_i[2] = '0;
assign pr_i[3] = '0;
assign pr_i[4] = '0;
assign pr_i[5] = '0;
assign pr_i[6] = '0;
assign pr_i[7] = '0;

endmodule
