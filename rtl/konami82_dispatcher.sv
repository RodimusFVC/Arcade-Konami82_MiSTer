//  Based on MAME timeplt.cpp, pooyan.cpp, rocnrope.cpp, tutankhm.cpp, junofrst.cpp, gyruss.cpp, circusc.cpp, tp84.cpp, gberet.cpp, k005849.cpp, mikie.cpp, shaolins.cpp, megazone.cpp, pandoras.cpp, pingpong.cpp, trackfld.cpp, trackfld_a.cpp, sbasketb.cpp, yiear.cpp, hyperspt.cpp, jailbrek.cpp, finalizr.cpp, rallyx.cpp, rallyx_v.cpp (Nicola Salmoria, Allard van der Bas, Chris Hardy, Mirko Buffoni, Couriersud, Aaron Giles, hap, Manuel Abadia, Jarek Parchanski, Zsolt Vasvari, Phil Stroffolino, Ernesto Corvi, BSD-3-Clause)
//  Copyright (C) 2026 Rodimus

module konami82_dispatcher
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] variant,
    input  logic  [3:0] rom_dec,
    input  logic  [7:0] game_flags2,
    input  logic [31:0][7:0] rom_map,
    output logic        ce_pix,

    input  logic  [7:0] in0,
    input  logic  [7:0] in1,
    input  logic  [7:0] in2,
    input  logic  [7:0] dsw0,
    input  logic  [7:0] dsw1,
    input  logic  [7:0] coin,

    input  logic [24:0] ioctl_addr,
    input  logic  [7:0] ioctl_dout,
    input  logic        ioctl_wr0,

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

    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    output logic        sdr_req,
    output logic [19:0] sdr_addr,
    input  logic  [7:0] sdr_data,
    input  logic        sdr_busy,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,

    input  logic        nv_dl,              // index-4 (.nvm) download write strobe, NVRAM games only
    input  logic [10:0] nv_a,               // nvram.v save read address
    output logic  [7:0] nv_q,

    output logic        ddr_en,             // ddr_rom byte port: main CPU programs kept in DDR3 (index 0 from 0x40000)
    output logic [24:0] ddr_a,
    input  logic  [7:0] ddr_q,
    input  logic        ddr_rdy
);

wire is_tp = variant == 8'd0 || variant == 8'd3 || variant == 8'd4 || variant == 8'd5;
wire [1:0] tp_sub = variant == 8'd3 ? 2'd1 : variant == 8'd4 ? 2'd2 : variant == 8'd5 ? 2'd3 : 2'd0;
wire is_po = variant == 8'd1;
wire is_rr = variant == 8'd2;
wire is_jf = variant == 8'd7;
wire is_gy = variant == 8'd8;
wire is_tk = variant == 8'd6 || is_jf;
wire is_cc = variant == 8'd9;
wire is_t8 = variant == 8'd10 || variant == 8'd11;
wire is_ck = variant == 8'd5;
wire is_gb = variant == 8'd12 || variant == 8'd23;     // Green Beret board: Green Beret / Rush'n Attack, Mr. Goemon
wire is_mk = variant == 8'd13;      // Mikie
wire is_sl = variant == 8'd14;      // Kicker / Shao-lin's Road
wire is_mz = variant == 8'd15;      // Mega Zone
wire is_pd = variant == 8'd16;      // Pandora's Palace
wire is_pg = variant == 8'd17;      // Konami's Ping-Pong
wire is_tf = variant == 8'd18 || variant == 8'd29 || variant == 8'd30;   // Track & Field board: Track & Field /
                                                                         // Hyper Olympic, Yie Ar Kung-Fu conversion, Reaktor
wire is_rk = variant == 8'd30;      // Reaktor (Z80 main CPU on z80_0)
wire [1:0] tf_game = variant == 8'd29 ? 2'd1 : variant == 8'd30 ? 2'd2 : 2'd0;
wire is_sb = variant == 8'd19;      // Super Basketball
wire is_ye = variant == 8'd20;      // Yie Ar Kung-Fu
wire is_hs = variant == 8'd21 || variant == 8'd22;     // Hyper Sports board: Hyper Sports / Hyper Olympic '84, Road Fighter
wire is_rf = variant == 8'd22;      // Road Fighter (no VLM5030)
wire is_mg = variant == 8'd23;      // Mr. Goemon (banked ROM window in DDR3)
wire is_jb = variant == 8'd24;      // Jail Break / Manhattan 24 Bunsyo
wire is_fz = variant == 8'd25;      // Finalizer
wire is_jg = variant == 8'd26 || variant == 8'd27 || variant == 8'd28;   // Jungler board: Jungler, Tactician, Loco-Motion
wire [1:0] jg_game = variant == 8'd27 ? 2'd1 : variant == 8'd28 ? 2'd2 : 2'd0;
wire is_vlm = is_tf | is_sb | is_ye | is_hs | is_jb;  // boards with the VLM5030 (Road Fighter leaves it idle)
wire is_qa = is_mk | is_sl | is_mz | is_pd | is_pg | is_vlm | is_fz;   // boards that own RAM pool block 8 themselves

logic        tp_ce, po_ce, rr_ce, tk_ce;
logic  [7:0] tp_r, tp_g, tp_b, po_r, po_g, po_b, rr_r, rr_g, rr_b, tk_r, tk_g, tk_b;
logic        tp_hs, tp_vs, tp_hb, tp_vb, po_hs, po_vs, po_hb, po_vb, rr_hs, rr_vs, rr_hb, rr_vb;
logic        tk_hs, tk_vs, tk_hb, tk_vb;
logic        gy_ce, gy_hs, gy_vs, gy_hb, gy_vb, gy_irq;
logic  [7:0] gy_r, gy_g, gy_b, gy_latch, gy_hs_d;
logic  [7:0] tp_latch, po_latch, rr_latch, tk_latch, tp_hs_d, po_hs_d, rr_hs_d, tk_hs_d;
logic        tp_irq, tp_mute, po_irq, po_mute, rr_irq, rr_mute, tk_irq, tk_mute;
logic        tp_wdr, po_wdr, rr_wdr, tk_wdr, gy_wdr;
logic [14:0] tp_r0a, po_r0a, rr_r0a, tk_r0a;
logic [13:0] tp_r1a, po_r1a, rr_r1a, tk_r1a;
logic [15:0] tp_r2a, po_r2a, rr_r2a, tk_r2a;
logic  [7:0] rom0_d, rom1_d, rom2_d;
logic [14:0] gy_r0a, gy_r0b_a;
logic [13:0] gy_r1a, gy_r1b_a;
logic [15:0] gy_r2a, gy_r2b_a;
logic  [7:0] rom0b_d, rom1b_d, rom2b_d;
logic        cc_ce, cc_hs, cc_vs, cc_hb, cc_vb, cc_irq;
logic  [7:0] cc_r, cc_g, cc_b, cc_latch, cc_hs_d;
logic [14:0] cc_r0a;
logic [13:0] cc_r1a;
logic [15:0] cc_r2a, cc_r2b_a;
logic        t8_ce, t8_hs, t8_vs, t8_hb, t8_vb, t8_irq;
logic  [7:0] t8_r, t8_g, t8_b, t8_latch, t8_hs_d;
logic [14:0] t8_r0a, t8_r0b_a;
logic [13:0] t8_r1a;
logic [15:0] t8_r2a, t8_r2b_a;
logic        gb_ce, gb_hs, gb_vs, gb_hb, gb_vb;
logic  [7:0] gb_r, gb_g, gb_b, gb_hs_d, rom4_d;
logic [13:0] gb_r1a;
logic [15:0] gb_r2a, gb_r4a;
logic        mk_ce, mk_hs, mk_vs, mk_hb, mk_vb, sl_ce, sl_hs, sl_vs, sl_hb, sl_vb, mz_ce, mz_hs, mz_vs, mz_hb, mz_vb;
logic        pd_ce, pd_hs, pd_vs, pd_hb, pd_vb, pg_ce, pg_hs, pg_vs, pg_hb, pg_vb;
logic  [7:0] mk_r, mk_g, mk_b, sl_r, sl_g, sl_b, mz_r, mz_g, mz_b, pd_r, pd_g, pd_b, pg_r, pg_g, pg_b;
logic  [7:0] mk_hs_d, sl_hs_d, mz_hs_d, pd_hs_d, pg_hs_d;
logic [14:0] sl_r0a, mz_r0a, pd_r0a, pg_r0a, pd_r0b_a;
logic [13:0] mk_r1a, sl_r1a, mz_r1a, pd_r1a, pg_r1a;
logic [15:0] mk_r2a, sl_r2a, mz_r2a, pd_r2a, pg_r2a, mk_r2b_a, mz_r2b_a, pd_r2b_a, mk_r4a;
logic [11:0] mz_mcu_a, pd_mcu_a;
logic        tf_ce, tf_hs, tf_vs, tf_hb, tf_vb, sb_ce, sb_hs, sb_vs, sb_hb, sb_vb, ye_ce, ye_hs, ye_vs, ye_hb, ye_vb;
logic  [7:0] tf_r, tf_g, tf_b, sb_r, sb_g, sb_b, ye_r, ye_g, ye_b, tf_hs_d, sb_hs_d, ye_hs_d;
logic [14:0] tf_r0a, sb_r0a, ye_r0a;
logic [15:0] tf_r2a, sb_r2a, ye_r2a, tf_r2b_a, sb_r2b_a, tf_r4a, sb_r4a, ye_r4a;
logic [12:0] tf_vlm_a, sb_vlm_a, ye_vlm_a;
logic        hs_ce, hs_hs, hs_vs, hs_hb, hs_vb, jb_ce, jb_hs, jb_vs, jb_hb, jb_vb, fz_ce, fz_hs, fz_vs, fz_hb, fz_vb;
logic  [7:0] hs_r, hs_g, hs_b, jb_r, jb_g, jb_b, fz_r, fz_g, fz_b, hs_hs_d, jb_hs_d, fz_hs_d, rom6_d;
logic [14:0] hs_r0b_a, jb_r0a;
logic [15:0] hs_r2a, hs_r4a, jb_r4a, fz_r2a, fz_r6a, fz_r2b_a, fz_r4a;
logic [12:0] hs_vlm_a, jb_vlm_a;
logic [11:0] fz_mcu_a;
logic        hs_drom_en, gb_drom_en, jb_drom_en, fz_drom_en;
logic [15:0] hs_drom_a, gb_drom_a, jb_drom_a, fz_drom_a;
logic        jg_ce, jg_hs, jg_vs, jg_hb, jg_vb, jg_irq, jg_mute, jg_wdr;
logic  [7:0] jg_r, jg_g, jg_b, jg_hs_d, jg_latch;
logic [14:0] jg_r0a;
logic [13:0] jg_r1a, jg_r1b_a;

/////////////////////////////  Shared CPU / sound chip pool  /////////////////////////////

// z80_0: Time Pilot, Pooyan, Gyruss, Green Beret, Ping-Pong, Jungler board, Reaktor main (WAIT_n from the Green Beret board:
//        Mr. Goemon's DDR3 ROM window)
chip_pool_pkg::z80r_i_t tp_z80_0_i, po_z80_0_i, gy_z80_0_i, gb_z80_0_i, pg_z80_0_i, jg_z80_0_i, tf_z80_0_i, z80_0_i;
chip_pool_pkg::z80r_o_t z80_0_o;
assign z80_0_i = is_rk ? tf_z80_0_i : is_jg ? jg_z80_0_i : is_pg ? pg_z80_0_i : is_gb ? gb_z80_0_i : is_gy ? gy_z80_0_i : is_po ? po_z80_0_i : tp_z80_0_i;

wire [15:0] z80_0_a;
wire  [7:0] z80_0_do;
wire        z80_0_m1_n, z80_0_mreq_n, z80_0_iorq_n, z80_0_rd_n, z80_0_wr_n, z80_0_rfsh_n;

t80sv_T80s #(.Mode(0), .T2Write(1), .IOWait(1)) z80_0
(
    .RESET_n(~reset & z80_0_i.reset_n), .CLK(clk), .CEN(z80_0_i.ce), .WAIT_n(~is_gb | z80_0_i.wait_n), .INT_n(z80_0_i.int_n), .NMI_n(z80_0_i.nmi_n), .BUSRQ_n(1'b1),
    .M1_n(z80_0_m1_n), .MREQ_n(z80_0_mreq_n), .IORQ_n(z80_0_iorq_n), .RD_n(z80_0_rd_n), .WR_n(z80_0_wr_n), .RFSH_n(z80_0_rfsh_n),
    .HALT_n(), .BUSAK_n(), .A(z80_0_a), .DI(z80_0_i.di), .DO(z80_0_do)
);

assign z80_0_o.a = z80_0_a;           assign z80_0_o.dout = z80_0_do;
assign z80_0_o.m1_n = z80_0_m1_n;     assign z80_0_o.mreq_n = z80_0_mreq_n; assign z80_0_o.iorq_n = z80_0_iorq_n;
assign z80_0_o.rd_n = z80_0_rd_n;     assign z80_0_o.wr_n = z80_0_wr_n;     assign z80_0_o.rfsh_n = z80_0_rfsh_n;

// z80_1: Time Pilot sound board, Juno First, Gyruss, Circus Charlie, Time Pilot '84, Mikie, Mega Zone, Pandora's Palace,
//        Track & Field, Super Basketball, Hyper Sports / Road Fighter sound
chip_pool_pkg::z80r_i_t tp_z80_1_i, jf_z80_1_i, gy_z80_1_i, cc_z80_1_i, t8_z80_1_i, mk_z80_1_i, mz_z80_1_i, pd_z80_1_i, z80_1_i;
chip_pool_pkg::z80r_i_t tf_z80_1_i, sb_z80_1_i, hs_z80_1_i;
chip_pool_pkg::z80r_o_t z80_1_o;
assign z80_1_i = is_hs ? hs_z80_1_i : is_tf ? tf_z80_1_i : is_sb ? sb_z80_1_i : is_mk ? mk_z80_1_i : is_mz ? mz_z80_1_i : is_pd ? pd_z80_1_i :
                 is_t8 ? t8_z80_1_i : is_cc ? cc_z80_1_i : is_gy ? gy_z80_1_i : is_jf ? jf_z80_1_i : tp_z80_1_i;

wire [15:0] z80_1_a;
wire  [7:0] z80_1_do;
wire        z80_1_m1_n, z80_1_mreq_n, z80_1_iorq_n, z80_1_rd_n, z80_1_wr_n, z80_1_rfsh_n;

t80sv_T80s #(.Mode(0), .T2Write(1), .IOWait(1)) z80_1
(
    .RESET_n(~reset & z80_1_i.reset_n), .CLK(clk), .CEN(z80_1_i.ce), .WAIT_n(1'b1), .INT_n(z80_1_i.int_n), .NMI_n(z80_1_i.nmi_n), .BUSRQ_n(1'b1),
    .M1_n(z80_1_m1_n), .MREQ_n(z80_1_mreq_n), .IORQ_n(z80_1_iorq_n), .RD_n(z80_1_rd_n), .WR_n(z80_1_wr_n), .RFSH_n(z80_1_rfsh_n),
    .HALT_n(), .BUSAK_n(), .A(z80_1_a), .DI(z80_1_i.di), .DO(z80_1_do)
);

assign z80_1_o.a = z80_1_a;           assign z80_1_o.dout = z80_1_do;
assign z80_1_o.m1_n = z80_1_m1_n;     assign z80_1_o.mreq_n = z80_1_mreq_n; assign z80_1_o.iorq_n = z80_1_iorq_n;
assign z80_1_o.rd_n = z80_1_rd_n;     assign z80_1_o.wr_n = z80_1_wr_n;     assign z80_1_o.rfsh_n = z80_1_rfsh_n;

// m6809_0: Roc'n Rope, Tutankham / Juno First, Gyruss sub, Circus Charlie, Time Pilot '84, Mikie, Kicker, Mega Zone,
//          Pandora's Palace CPU A, Track & Field, Super Basketball, Yie Ar Kung-Fu
chip_pool_pkg::m6809_i_t rr_m6809_0_i, tk_m6809_0_i, gy_m6809_0_i, cc_m6809_0_i, t8_m6809_0_i, m6809_0_i;
chip_pool_pkg::m6809_i_t mk_m6809_0_i, sl_m6809_0_i, mz_m6809_0_i, pd_m6809_0_i, tf_m6809_0_i, sb_m6809_0_i, ye_m6809_0_i,
                          hs_m6809_0_i, jb_m6809_0_i, fz_m6809_0_i;
chip_pool_pkg::m6809_o_t m6809_0_o;
assign m6809_0_i = is_hs ? hs_m6809_0_i : is_jb ? jb_m6809_0_i : is_fz ? fz_m6809_0_i : is_tf ? tf_m6809_0_i : is_sb ? sb_m6809_0_i : is_ye ? ye_m6809_0_i :
                   is_mk ? mk_m6809_0_i : is_sl ? sl_m6809_0_i : is_mz ? mz_m6809_0_i : is_pd ? pd_m6809_0_i :
                   is_t8 ? t8_m6809_0_i : is_cc ? cc_m6809_0_i : is_gy ? gy_m6809_0_i : is_tk ? tk_m6809_0_i : rr_m6809_0_i;

wire [15:0] m6809_0_a;
wire  [7:0] m6809_0_do;
wire        m6809_0_rw, m6809_0_lic;

// Read data registered once: the CPU samples D only at the E fall, once per E cycle, many clocks after the address
// settles, so one clock of latency is free. It takes the board read decode and this mux out of the CPU's ALU path.
logic [7:0] m6809_0_d;
always_ff @(posedge clk) m6809_0_d <= m6809_0_i.d;

m6809sv #(.MODEL("MC6809E")) m6809_0      // chips-repo m6809sv; E / Q levels from the board
(
    .clk(clk), .cen4(1'b0), .e_in(m6809_0_i.e), .q_in(m6809_0_i.q), .reset_n(~reset & m6809_0_i.reset_n), .halt_n(1'b1),
    .nmi_n(m6809_0_i.nmi_n), .firq_n(m6809_0_i.firq_n), .irq_n(m6809_0_i.irq_n), .mrdy(1'b1), .dmabreq_n(1'b1), .tsc(1'b0),
    .d(m6809_0_d), .a(m6809_0_a), .dout(m6809_0_do), .rw(m6809_0_rw), .ba(), .bs(), .e(), .q(), .lic(m6809_0_lic), .avma(),
    .busy(), .drive()
);

assign m6809_0_o.a = m6809_0_a;  assign m6809_0_o.dout = m6809_0_do;  assign m6809_0_o.rw = m6809_0_rw;  assign m6809_0_o.lic = m6809_0_lic;
assign m6809_0_o.ba = 1'b0;  assign m6809_0_o.bs = 1'b0;  assign m6809_0_o.e = m6809_0_i.e;  assign m6809_0_o.q = m6809_0_i.q;
assign m6809_0_o.avma = 1'b0;  assign m6809_0_o.busy = 1'b0;  assign m6809_0_o.drive = 1'b1;   // unused by the boards

// m6809_1: Time Pilot '84 sub, Pandora's Palace CPU B
chip_pool_pkg::m6809_i_t t8_m6809_1_i, pd_m6809_1_i, m6809_1_i;
chip_pool_pkg::m6809_o_t m6809_1_o;
assign m6809_1_i = is_pd ? pd_m6809_1_i : t8_m6809_1_i;

wire [15:0] m6809_1_a;
wire  [7:0] m6809_1_do;
wire        m6809_1_rw, m6809_1_lic;

m6809sv #(.MODEL("MC6809E")) m6809_1      // chips-repo m6809sv; E / Q levels from the board
(
    .clk(clk), .cen4(1'b0), .e_in(m6809_1_i.e), .q_in(m6809_1_i.q), .reset_n(~reset & m6809_1_i.reset_n), .halt_n(1'b1),
    .nmi_n(m6809_1_i.nmi_n), .firq_n(m6809_1_i.firq_n), .irq_n(m6809_1_i.irq_n), .mrdy(1'b1), .dmabreq_n(1'b1), .tsc(1'b0),
    .d(m6809_1_i.d), .a(m6809_1_a), .dout(m6809_1_do), .rw(m6809_1_rw), .ba(), .bs(), .e(), .q(), .lic(m6809_1_lic), .avma(),
    .busy(), .drive()
);

assign m6809_1_o.a = m6809_1_a;  assign m6809_1_o.dout = m6809_1_do;  assign m6809_1_o.rw = m6809_1_rw;  assign m6809_1_o.lic = m6809_1_lic;
assign m6809_1_o.ba = 1'b0;  assign m6809_1_o.bs = 1'b0;  assign m6809_1_o.e = m6809_1_i.e;  assign m6809_1_o.q = m6809_1_i.q;
assign m6809_1_o.avma = 1'b0;  assign m6809_1_o.busy = 1'b0;  assign m6809_1_o.drive = 1'b1;   // unused by the boards

// g_ay 0-4: Time Pilot sound board 0-1, Juno First 0, Gyruss 0-4, Mega Zone 0, Pandora's Palace 0
// ay8910sv, default tables (legacy output, 1 kOhm loads; Gyruss applies its own load curve to ch_idx). PORTA_PINS / PORTB_PINS =
// the union of the boards sharing the slot: slot 0 = Time Pilot ay1 / Pandora's Palace (ports A + B read), Juno First / Mega Zone (A),
// slot 2 = Gyruss ay3 (A); the other slots have no port read callback.
chip_pool_pkg::ay8910_i_t [1:0] tp_ay_i;
chip_pool_pkg::ay8910_i_t [0:0] jf_ay_i;
chip_pool_pkg::ay8910_i_t [4:0] gy_ay_i;
chip_pool_pkg::ay8910_i_t       mz_ay_i, pd_ay_i;
chip_pool_pkg::ay8910_o_t [4:0] ay_o;

genvar ai;
generate
    for (ai = 0; ai < 5; ai = ai + 1) begin : g_ay
        chip_pool_pkg::ay8910_i_t i;
        if (ai == 0)      begin : g0 assign i = is_mz ? mz_ay_i : is_pd ? pd_ay_i : is_gy ? gy_ay_i[ai] : is_jf ? jf_ay_i[0] : tp_ay_i[ai]; end
        else if (ai == 1) begin : g1 assign i = is_gy ? gy_ay_i[ai] : tp_ay_i[ai]; end
        else              begin : gn assign i = gy_ay_i[ai]; end
        localparam bit PA = (ai == 0) || (ai == 2);
        localparam bit PB = (ai == 0);
        ay8910sv_fleet #(.PORTA_PINS(PA), .PORTB_PINS(PB)) ay (.clk(clk), .i(i), .o(ay_o[ai]));
    end
endgenerate

// mcs48_0: Juno First, Gyruss, Mega Zone, Pandora's Palace, Finalizer
chip_pool_pkg::mcs48_i_t jf_mcs48_0_i, gy_mcs48_0_i, mz_mcs48_0_i, pd_mcs48_0_i, fz_mcs48_0_i, mcs48_0_i;
chip_pool_pkg::mcs48_o_t mcs48_0_o;
assign mcs48_0_i = is_fz ? fz_mcs48_0_i : is_mz ? mz_mcs48_0_i : is_pd ? pd_mcs48_0_i : is_gy ? gy_mcs48_0_i : jf_mcs48_0_i;

wire  [7:0] mcu_p1, mcu_p2, mcu_db;
wire [11:0] mcu_pa;
wire        mcu_rd_n, mcu_wr_n, mcu_ale, mcu_db_dir;

t48sv_t8039_notri_extrom #(
    .gate_port_input_g (0),
    .ram_addr_width_g  (7)
) mcs48_0 (
    .xtal_i(clk), .xtal_en_i(mcs48_0_i.xtal_en), .reset_n_i(~reset),
    .t0_i(1'b0), .t0_o(), .t0_dir_o(), .int_n_i(mcs48_0_i.int_n), .ea_i(1'b0),
    .rd_n_o(mcu_rd_n), .psen_n_o(), .wr_n_o(mcu_wr_n), .ale_o(mcu_ale),
    .db_i(mcs48_0_i.db), .db_o(mcu_db), .db_dir_o(mcu_db_dir), .t1_i(1'b0),
    .p2_i(8'hFF), .p2_o(mcu_p2), .p2l_low_imp_o(), .p2h_low_imp_o(),
    .p1_i(8'hFF), .p1_o(mcu_p1), .p1_low_imp_o(), .prog_n_o(),
    .pmem_addr_o(mcu_pa), .pmem_data_i(mcs48_0_i.pmem_d)
);

assign mcs48_0_o.p1 = mcu_p1;  assign mcs48_0_o.p2 = mcu_p2;  assign mcs48_0_o.pmem_a = mcu_pa;  assign mcs48_0_o.rd_n = mcu_rd_n;
assign mcs48_0_o.wr_n = mcu_wr_n;  assign mcs48_0_o.ale = mcu_ale;  assign mcs48_0_o.db = mcu_db;  assign mcs48_0_o.db_dir = mcu_db_dir;

// g_sn76489 0-2: Circus Charlie 0-1, Time Pilot '84 0-2, Green Beret 0, Mikie 0-1, Kicker 0-1, Ping-Pong 0,
//                Track & Field 0, Super Basketball 0, Yie Ar Kung-Fu 0
chip_pool_pkg::sn76489_i_t [1:0] cc_sn76489_i, mk_sn76489_i, sl_sn76489_i;
chip_pool_pkg::sn76489_i_t [2:0] t8_sn76489_i;
chip_pool_pkg::sn76489_i_t       gb_sn76489_i, pg_sn76489_i, tf_sn76489_i, sb_sn76489_i, ye_sn76489_i,
                                 hs_sn76489_i, jb_sn76489_i, fz_sn76489_i;
chip_pool_pkg::sn76489_o_t [2:0] sn76489_o;

reg  [9:0] sn_dc_div = 10'd0;
always @(posedge clk) sn_dc_div <= sn_dc_div + 10'd1;
wire       sn_dc_tick = (sn_dc_div == 10'd0);

genvar si;
generate
    for (si = 0; si < 3; si = si + 1) begin : g_sn76489
        chip_pool_pkg::sn76489_i_t i;
        if (si == 0)      begin : gb assign i = is_hs ? hs_sn76489_i : is_jb ? jb_sn76489_i : is_fz ? fz_sn76489_i : is_tf ? tf_sn76489_i : is_sb ? sb_sn76489_i : is_ye ? ye_sn76489_i :
                                                is_mk ? mk_sn76489_i[si] : is_sl ? sl_sn76489_i[si] : is_pg ? pg_sn76489_i :
                                                is_t8 ? t8_sn76489_i[si] : is_gb ? gb_sn76489_i : cc_sn76489_i[si]; end
        else if (si == 1) begin : gc assign i = is_mk ? mk_sn76489_i[si] : is_sl ? sl_sn76489_i[si] :
                                                is_t8 ? t8_sn76489_i[si] : cc_sn76489_i[si]; end
        else              begin : gt assign i = t8_sn76489_i[si]; end
        wire signed [10:0] snd_u;                   // real chip's output, 0..1020
        wire               ready;
        sn76489sv #(.VARIANT(1)) sn76489            // SN76489A on every Konami82 board
        (
            .rst(i.rst), .clk(clk), .ce(i.ce), .wr_n(i.wr_n), .cs_n(i.cs_n), .din(i.din), .sound(snd_u), .ready(ready)
        );
        // the boards' mixers take a bipolar +-1020 swing: remove the DC (leaky integrator, 2^-15 per sn_dc_tick),
        // double it, saturate to 11 bits
        reg  signed [25:0] dc = 26'sd0;
        wire signed [12:0] x  = $signed({2'b00, snd_u}) - $signed({{2{dc[25]}}, dc[25:15]});
        wire signed [13:0] x2 = {x, 1'b0};
        always @(posedge clk) if (sn_dc_tick) dc <= dc + {{13{x[12]}}, x};
        assign sn76489_o[si].sound = (x2 > 14'sd1023) ? 11'sd1023 : (x2 < -14'sd1023) ? -11'sd1023 : x2[10:0];
        assign sn76489_o[si].ready = ready;
    end
endgenerate

chip_pool_pkg::k084_i_t k084_0_i;
chip_pool_pkg::k084_o_t k084_0_o;
k084 k084_0
(
    .clk(clk),
    .reset(k084_0_i.reset),
    .cen_6m(k084_0_i.cen_6m),
    .hblank(k084_0_i.hblank),
    .vblank(k084_0_i.vblank),
    .blank(k084_0_i.blank),
    .aux_en(k084_0_i.aux_en),
    .stars_en(k084_0_i.stars_en),
    .hff(k084_0_i.hff),
    .h8q(k084_0_i.h8q),
    .v1(k084_0_i.v1),
    .v2(k084_0_i.v2),
    .hpos_hi(k084_0_i.hpos_hi),
    .wd_kick(k084_0_i.wd_kick),
    .bootleg_mode(k084_0_i.bootleg_mode),
    .star_r(k084_0_o.star_r),
    .star_g(k084_0_o.star_g),
    .star_b(k084_0_o.star_b),
    .star_on(k084_0_o.star_on),
    .wd_reset(k084_0_o.wd_reset)
);

chip_pool_pkg::tc8830f_i_t tc8830f_0_i;
chip_pool_pkg::tc8830f_o_t tc8830f_0_o;
logic [16:0] tc_rom_addr;
tc8830f tc8830f_0
(
    .clk(clk), .reset(reset | ~is_ck | tc8830f_0_i.reset), .pause(tc8830f_0_i.pause),
    .p_wr(tc8830f_0_i.p_wr), .p_data(tc8830f_0_i.p_data), .acl(tc8830f_0_i.acl),
    .rom_req(sdr_req), .rom_addr(tc_rom_addr), .rom_data(sdr_data), .rom_busy(sdr_busy),
    .out(tc8830f_0_o.out)
);

// vlm5030_0: Track & Field, Super Basketball, Yie Ar Kung-Fu. The board drives i.d (CPU data, or the speech ROM byte
// on ROM channel 13 while me_l is low), oscen (3.579545 MHz) and the RST / ST / VCU pins.
chip_pool_pkg::vlm5030_i_t tf_vlm_i, sb_vlm_i, ye_vlm_i, hs_vlm_i, jb_vlm_i, vlm_0_i;
chip_pool_pkg::vlm5030_o_t vlm_0_o;
assign vlm_0_i = is_hs ? hs_vlm_i : is_jb ? jb_vlm_i : is_tf ? tf_vlm_i : is_sb ? sb_vlm_i : ye_vlm_i;

vlm5030_lpc vlm5030_0
(
    .clk(clk), .reset(reset | ~is_vlm), .i_oscen(vlm_0_i.oscen), .i_rst(vlm_0_i.rst), .i_start(vlm_0_i.start),
    .i_vcu(vlm_0_i.vcu), .i_d(vlm_0_i.d), .o_a(vlm_0_o.a), .o_me_l(vlm_0_o.me_l), .o_mte(vlm_0_o.mte),
    .o_bsy(vlm_0_o.bsy), .o_dao(vlm_0_o.dao), .o_audio(vlm_0_o.audio)
);

/////////////////////////////  Shared ROM blocks  /////////////////////////////

//   port B: 0 rom0, 1 rom1, 2 rom2, 3 rom3, 4 Time Pilot sound ROM, 5 Juno First blitter ROM, 6 rom6 (Finalizer)
//   port A: 8 rom0b, 9 rom1b, 10 rom2b, 11 8039 ROM (Juno First, Mega Zone, Pandora's Palace, Finalizer), 12 rom4,
//           13 VLM5030 speech ROM (Track & Field, Super Basketball, Yie Ar Kung-Fu, Hyper Sports, Jail Break)
// Main CPU programs of the Hyper Sports, Jail Break and Finalizer boards (and Mr. Goemon's banked ROM) are not in
// these banks: they stay in DDR3 (ddr_rom, top level), index 0 0x40000-0x4FFFF, read through ddr_a / ddr_q.
//           (port A also loads, on the write strobe)
// ROM load decode is by index-0 address only, never by variant: the variant (index 1) arrives after the ROMs.
// 16 banks fill the 4-bit bank number, so every bank number a channel computes is a real bank.
localparam NBANK = 16;

wire [13:0] cc_r3a;
wire [12:0] t8_r3a;
wire [11:0] jf_r3a;
wire  [7:0] rom3_d;
logic [12:0] snd_rom_a;
logic [14:0] blt_rom_a;
logic [11:0] jf_mcu_a;
logic  [7:0] snd_rom_d, blt_rom_d, jf_mcu_d, vlm_rom_d;

logic [15:0] ch_a[16];
logic  [7:0] ch_d[16];
always_comb begin
    for (int c = 0; c < 16; c++) ch_a[c] = 16'd0;
    ch_a[0]  = {1'b0, is_jg ? jg_r0a : is_jb ? jb_r0a : is_tf ? tf_r0a : is_sb ? sb_r0a : is_ye ? ye_r0a :
                      is_sl ? sl_r0a : is_mz ? mz_r0a : is_pd ? pd_r0a : is_pg ? pg_r0a :
                      is_t8 ? t8_r0a : is_cc ? cc_r0a : is_gy ? gy_r0a : is_tk ? tk_r0a : is_rr ? rr_r0a : is_po ? po_r0a : tp_r0a};
    ch_a[1]  = {2'b00, is_jg ? jg_r1a : is_mk ? mk_r1a : is_sl ? sl_r1a : is_mz ? mz_r1a : is_pd ? pd_r1a : is_pg ? pg_r1a :
                       is_gb ? gb_r1a : is_t8 ? t8_r1a : is_cc ? cc_r1a : is_gy ? gy_r1a : is_tk ? tk_r1a : is_rr ? rr_r1a : is_po ? po_r1a : tp_r1a};
    ch_a[2]  = is_hs ? hs_r2a : is_fz ? fz_r2a : is_tf ? tf_r2a : is_sb ? sb_r2a : is_ye ? ye_r2a :
               is_mk ? mk_r2a : is_sl ? sl_r2a : is_mz ? mz_r2a : is_pd ? pd_r2a : is_pg ? pg_r2a :
               is_gb ? gb_r2a : is_t8 ? t8_r2a : is_cc ? cc_r2a : is_gy ? gy_r2a : is_tk ? tk_r2a : is_rr ? rr_r2a : is_po ? po_r2a : tp_r2a;
    ch_a[3]  = {2'b00, is_cc ? cc_r3a : is_t8 ? {1'b0, t8_r3a} : {2'b00, jf_r3a}};
    ch_a[4]  = {3'b000, snd_rom_a};
    ch_a[5]  = {1'b0, blt_rom_a};
    ch_a[6]  = fz_r6a;
    ch_a[8]  = {1'b0, is_hs ? hs_r0b_a : is_pd ? pd_r0b_a : is_t8 ? t8_r0b_a : gy_r0b_a};
    ch_a[9]  = {2'b00, is_jg ? jg_r1b_a : gy_r1b_a};
    ch_a[10] = is_fz ? fz_r2b_a : is_tf ? tf_r2b_a : is_sb ? sb_r2b_a :
               is_mk ? mk_r2b_a : is_mz ? mz_r2b_a : is_pd ? pd_r2b_a : is_t8 ? t8_r2b_a : is_cc ? cc_r2b_a : gy_r2b_a;
    ch_a[11] = {4'd0, is_fz ? fz_mcu_a : is_mz ? mz_mcu_a : is_pd ? pd_mcu_a : jf_mcu_a};
    ch_a[12] = is_hs ? hs_r4a : is_jb ? jb_r4a : is_fz ? fz_r4a : is_tf ? tf_r4a : is_sb ? sb_r4a : is_ye ? ye_r4a : is_mk ? mk_r4a : gb_r4a;
    ch_a[13] = {3'b000, is_hs ? hs_vlm_a : is_jb ? jb_vlm_a : is_tf ? tf_vlm_a : is_sb ? sb_vlm_a : ye_vlm_a};
end

assign rom0_d = ch_d[0];   assign rom1_d = ch_d[1];   assign rom2_d = ch_d[2];   assign rom3_d = ch_d[3];
assign snd_rom_d = ch_d[4];   assign blt_rom_d = ch_d[5];
assign rom0b_d = ch_d[8];  assign rom1b_d = ch_d[9];  assign rom2b_d = ch_d[10]; assign jf_mcu_d = ch_d[11];
assign rom4_d = ch_d[12];  assign vlm_rom_d = ch_d[13];  assign rom6_d = ch_d[6];

logic [3:0] own_a[NBANK], own_b[NBANK];
always_ff @(posedge clk)
    for (int b = 0; b < NBANK; b++) {own_a[b], own_b[b]} <= rom_map[16 + b];

wire  [3:0] ch_bank[16];
logic [3:0] rd_bank[16];
logic       rd_own[16];
genvar ci;
generate
    for (ci = 0; ci < 16; ci = ci + 1) begin : g_ch
        assign ch_bank[ci] = rom_map[ci][3:0] + {1'b0, ch_a[ci][15:13]};
        wire [3:0] owner = ci < 8 ? own_b[ch_bank[ci]] : own_a[ch_bank[ci]];
        always_ff @(posedge clk) begin
            rd_bank[ci] <= ch_bank[ci];
            rd_own[ci]  <= owner == ci;
        end
    end
endgenerate

wire  [7:0] bank_qa[16], bank_qb[16];
always_comb
    for (int c = 0; c < 16; c++) ch_d[c] = ~rd_own[c] ? 8'd0 : c < 8 ? bank_qb[rd_bank[c]] : bank_qa[rd_bank[c]];

genvar bi;
generate
    for (bi = 0; bi < NBANK; bi = bi + 1) begin : g_bank
        wire        ld  = ioctl_wr0 && ioctl_addr[24:13] == 12'(bi);
        wire [12:0] a_b = ch_a[{1'b0, own_b[bi][2:0]}][12:0];
        wire [12:0] a_a = ch_a[{1'b1, own_a[bi][2:0]}][12:0];
        dpram_dc #(.widthad_a(13)) rom
        (
            .clock_a(clk), .address_a(ld ? ioctl_addr[12:0] : a_a), .data_a(ioctl_dout), .wren_a(ld), .q_a(bank_qa[bi]),
            .clock_b(clk), .address_b(a_b), .q_b(bank_qb[bi])
        );
    end
endgenerate

/////////////////////////////  Shared ROM blocks: PROMs  /////////////////////////////

// PROM blocks: prom_w14_pal = Time Pilot B4 / Pooyan palette, prom_w20_pal = Roc'n Rope / Gyruss palette,
// prom_cc_pal / clut / slut = Circus Charlie / Green Beret / Mega Zone / Pandora's Palace / Ping-Pong / Track & Field
// (palette + two 256-byte LUTs at 24000: 24020 = cc "clut" block, 24120 = cc "slut" block; Mega Zone, Pandora's Palace
// and Track & Field keep the sprite LUT at 24020, Ping-Pong the char LUT; Yie Ar Kung-Fu uses the palette only; Jungler
// board: palette, colour lookup PROM at 24020, bullet dots PROM at 24120),
// prom_t8_r / g / b / clut / slut = Time Pilot '84 / Mikie / Kicker / Super Basketball (R, G, B, char LUT, sprite LUT
// at 22000), the rest one board each
wire ld_w14 = ioctl_wr0 && ioctl_addr[24:10] == 15'h0050;
wire ld_w20 = ioctl_wr0 && ioctl_addr[24:10] == 15'h0080;
wire ld_w22 = ioctl_wr0 && ioctl_addr[24:11] == 14'h0044;
wire ld_w24 = ioctl_wr0 && ioctl_addr[24:10] == 15'h0090;
wire [9:0] dl_020 = ioctl_addr[9:0] - 10'h020;
wire [9:0] dl_040 = ioctl_addr[9:0] - 10'h040;
wire [9:0] dl_120 = ioctl_addr[9:0] - 10'h120;
wire ld_pal  = ioctl_addr[9:5] == 5'd0;
wire ld_020  = ioctl_addr[9:0] >= 10'h020 && ioctl_addr[9:0] < 10'h120;
wire ld_120  = ioctl_addr[9:0] >= 10'h120 && ioctl_addr[9:0] < 10'h220;
wire ld_020w = ioctl_addr[9:0] >= 10'h020 && ioctl_addr[9:0] < 10'h220;
wire ld_040w = ioctl_addr[9:0] >= 10'h040 && ioctl_addr[9:0] < 10'h240;

logic [8:0] tp_prom_lut_a, gy_prom_lut_a;
logic [7:0] po_prom_clut_a, po_prom_slut_a, rr_prom_slut_a, rr_prom_clut_a, cc_prom_slut_a, cc_prom_clut_a;
logic [7:0] t8_prom_r_a, t8_prom_g_a, t8_prom_b_a, t8_prom_clut_a, t8_prom_slut_a;
logic [4:0] tp_prom_pal0_a, tp_prom_pal1_a, po_prom_pal_a, rr_prom_pal_a, gy_prom_pal_a, cc_prom_pal_a, gb_prom_pal_a;
logic [7:0] gb_prom_clut_a, gb_prom_slut_a;
logic [4:0] mz_prom_pal_a, pd_prom_pal_a, pg_prom_pal_a;
logic [7:0] mz_prom_clut_a, mz_prom_slut_a, pd_prom_clut_a, pd_prom_slut_a, pg_prom_clut_a, pg_prom_slut_a;
logic [7:0] mk_prom_r_a, mk_prom_g_a, mk_prom_b_a, mk_prom_clut_a, mk_prom_slut_a;
logic [7:0] sl_prom_r_a, sl_prom_g_a, sl_prom_b_a, sl_prom_clut_a, sl_prom_slut_a;
logic [7:0] sb_prom_r_a, sb_prom_g_a, sb_prom_b_a, sb_prom_clut_a, sb_prom_slut_a;
logic [4:0] tf_prom_pal_a, ye_prom_pal_a;
logic [7:0] tf_prom_clut_a, tf_prom_slut_a;
logic [4:0] hs_prom_pal_a;
logic [7:0] hs_prom_clut_a, hs_prom_slut_a, jb_prom_rg_a, jb_prom_bl_a, jb_prom_clut_a, jb_prom_slut_a;
logic [7:0] fz_prom_rg_a, fz_prom_bl_a, fz_prom_clut_a, fz_prom_slut_a;
logic [4:0] jg_prom_pal_a;
logic [7:0] jg_prom_lut_a, jg_prom_dot_a;
logic [7:0] tp_prom_lut_q, gy_prom_lut_q, po_prom_clut_q, po_prom_slut_q, rr_prom_slut_q, rr_prom_clut_q;
logic [7:0] cc_prom_slut_q, cc_prom_clut_q, t8_prom_r_q, t8_prom_g_q, t8_prom_b_q, t8_prom_clut_q, t8_prom_slut_q;
logic [7:0] w14_pal_q, tp_prom_pal1_q, w20_pal_q, cc_prom_pal_q;

dpram_dc #(.widthad_a(5)) prom_w14_pal
(
    .clock_a(clk), .address_a(ioctl_addr[4:0]), .data_a(ioctl_dout), .wren_a(ld_w14 && ld_pal),
    .clock_b(clk), .address_b(is_po ? po_prom_pal_a : tp_prom_pal0_a), .q_b(w14_pal_q)
);
dpram_dc #(.widthad_a(5)) prom_tp_pal1
(
    .clock_a(clk), .address_a(ioctl_addr[4:0]), .data_a(ioctl_dout), .wren_a(ld_w14 && ioctl_addr[9:5] == 5'd1),
    .clock_b(clk), .address_b(tp_prom_pal1_a), .q_b(tp_prom_pal1_q)
);
dpram_dc #(.widthad_a(9)) prom_tp_lut
(
    .clock_a(clk), .address_a(dl_040[8:0]), .data_a(ioctl_dout), .wren_a(ld_w14 && ld_040w),
    .clock_b(clk), .address_b(tp_prom_lut_a), .q_b(tp_prom_lut_q)
);
dpram_dc #(.widthad_a(8)) prom_po_clut
(
    .clock_a(clk), .address_a(dl_020[7:0]), .data_a(ioctl_dout), .wren_a(ld_w14 && ld_020),
    .clock_b(clk), .address_b(po_prom_clut_a), .q_b(po_prom_clut_q)
);
dpram_dc #(.widthad_a(8)) prom_po_slut
(
    .clock_a(clk), .address_a(dl_120[7:0]), .data_a(ioctl_dout), .wren_a(ld_w14 && ld_120),
    .clock_b(clk), .address_b(po_prom_slut_a), .q_b(po_prom_slut_q)
);
dpram_dc #(.widthad_a(5)) prom_w20_pal
(
    .clock_a(clk), .address_a(ioctl_addr[4:0]), .data_a(ioctl_dout), .wren_a(ld_w20 && ld_pal),
    .clock_b(clk), .address_b(is_gy ? gy_prom_pal_a : rr_prom_pal_a), .q_b(w20_pal_q)
);
dpram_dc #(.widthad_a(8)) prom_rr_slut
(
    .clock_a(clk), .address_a(dl_020[7:0]), .data_a(ioctl_dout), .wren_a(ld_w20 && ld_020),
    .clock_b(clk), .address_b(rr_prom_slut_a), .q_b(rr_prom_slut_q)
);
dpram_dc #(.widthad_a(8)) prom_rr_clut
(
    .clock_a(clk), .address_a(dl_120[7:0]), .data_a(ioctl_dout), .wren_a(ld_w20 && ld_120),
    .clock_b(clk), .address_b(rr_prom_clut_a), .q_b(rr_prom_clut_q)
);
dpram_dc #(.widthad_a(9)) prom_gy_lut
(
    .clock_a(clk), .address_a(dl_020[8:0]), .data_a(ioctl_dout), .wren_a(ld_w20 && ld_020w),
    .clock_b(clk), .address_b(gy_prom_lut_a), .q_b(gy_prom_lut_q)
);
dpram_dc #(.widthad_a(5)) prom_cc_pal
(
    .clock_a(clk), .address_a(ioctl_addr[4:0]), .data_a(ioctl_dout), .wren_a(ld_w24 && ld_pal),
    .clock_b(clk), .address_b(is_jg ? jg_prom_pal_a : is_gb ? gb_prom_pal_a : is_mz ? mz_prom_pal_a : is_pd ? pd_prom_pal_a : is_pg ? pg_prom_pal_a :
                              is_hs ? hs_prom_pal_a : is_tf ? tf_prom_pal_a : is_ye ? ye_prom_pal_a : cc_prom_pal_a), .q_b(cc_prom_pal_q)
);
dpram_dc #(.widthad_a(8)) prom_cc_clut
(
    .clock_a(clk), .address_a(dl_020[7:0]), .data_a(ioctl_dout), .wren_a(ld_w24 && ld_020),
    .clock_b(clk), .address_b(is_jg ? jg_prom_lut_a : is_gb ? gb_prom_clut_a : is_mz ? mz_prom_slut_a : is_pd ? pd_prom_slut_a : is_pg ? pg_prom_clut_a :
                              is_hs ? hs_prom_slut_a : is_tf ? tf_prom_slut_a : cc_prom_clut_a), .q_b(cc_prom_clut_q)
);
dpram_dc #(.widthad_a(8)) prom_cc_slut
(
    .clock_a(clk), .address_a(dl_120[7:0]), .data_a(ioctl_dout), .wren_a(ld_w24 && ld_120),
    .clock_b(clk), .address_b(is_jg ? jg_prom_dot_a : is_gb ? gb_prom_slut_a : is_mz ? mz_prom_clut_a : is_pd ? pd_prom_clut_a : is_pg ? pg_prom_slut_a :
                              is_hs ? hs_prom_clut_a : is_tf ? tf_prom_clut_a : cc_prom_slut_a), .q_b(cc_prom_slut_q)
);
dpram_dc #(.widthad_a(8)) prom_t8_r
(
    .clock_a(clk), .address_a(ioctl_addr[7:0]), .data_a(ioctl_dout), .wren_a(ld_w22 && ioctl_addr[10:8] == 3'd0),
    .clock_b(clk), .address_b(is_jb ? jb_prom_rg_a : is_fz ? fz_prom_rg_a : is_mk ? mk_prom_r_a : is_sl ? sl_prom_r_a : is_sb ? sb_prom_r_a : t8_prom_r_a), .q_b(t8_prom_r_q)
);
dpram_dc #(.widthad_a(8)) prom_t8_g
(
    .clock_a(clk), .address_a(ioctl_addr[7:0]), .data_a(ioctl_dout), .wren_a(ld_w22 && ioctl_addr[10:8] == 3'd1),
    .clock_b(clk), .address_b(is_jb ? jb_prom_bl_a : is_fz ? fz_prom_bl_a : is_mk ? mk_prom_g_a : is_sl ? sl_prom_g_a : is_sb ? sb_prom_g_a : t8_prom_g_a), .q_b(t8_prom_g_q)
);
dpram_dc #(.widthad_a(8)) prom_t8_b
(
    .clock_a(clk), .address_a(ioctl_addr[7:0]), .data_a(ioctl_dout), .wren_a(ld_w22 && ioctl_addr[10:8] == 3'd2),
    .clock_b(clk), .address_b(is_mk ? mk_prom_b_a : is_sl ? sl_prom_b_a : is_sb ? sb_prom_b_a : t8_prom_b_a), .q_b(t8_prom_b_q)
);
dpram_dc #(.widthad_a(8)) prom_t8_clut
(
    .clock_a(clk), .address_a(ioctl_addr[7:0]), .data_a(ioctl_dout), .wren_a(ld_w22 && ioctl_addr[10:8] == 3'd3),
    .clock_b(clk), .address_b(is_jb ? jb_prom_clut_a : is_fz ? fz_prom_clut_a : is_mk ? mk_prom_clut_a : is_sl ? sl_prom_clut_a : is_sb ? sb_prom_clut_a : t8_prom_clut_a), .q_b(t8_prom_clut_q)
);
dpram_dc #(.widthad_a(8)) prom_t8_slut
(
    .clock_a(clk), .address_a(ioctl_addr[7:0]), .data_a(ioctl_dout), .wren_a(ld_w22 && ioctl_addr[10:8] == 3'd4),
    .clock_b(clk), .address_b(is_jb ? jb_prom_slut_a : is_fz ? fz_prom_slut_a : is_mk ? mk_prom_slut_a : is_sl ? sl_prom_slut_a : is_sb ? sb_prom_slut_a : t8_prom_slut_a), .q_b(t8_prom_slut_q)
);

/////////////////////////////  Shared RAM pool  /////////////////////////////

//   block 0 (4K)  work RAM: every main board (TP '84 = main / sub shared RAM); port B = hiscore where the board uses it
//   block 1 (2K)  video RAM: Time Pilot, Pooyan, Roc'n Rope, Gyruss, Circus Charlie, TP '84, Green Beret
//   block 2 (2K)  colour RAM: same boards
//   block 3 (2K)  sprite RAM 1 (TP, Pooyan) | sprite RAM A (Roc'n Rope) | main / sub shared RAM (Gyruss) |
//                 object RAM (Circus Charlie) | sub RAM (TP '84) | sprite RAM banks (Green Beret; Mr. Goemon:
//                 + ROM cache tags at 200-27F)
//   block 4 (2K)  sprite RAM 2 (TP, Pooyan) | sprite RAM B (Roc'n Rope) | sub RAM (Gyruss) | sprite buffer (Circus Charlie) |
//                 005849 scroll RAM (Green Beret; Mr. Goemon: + ROM cache words at 400-7FF)
//   block 5 (256) sprite line buffer 0: TP, Pooyan, Roc'n Rope, Gyruss, Circus Charlie, TP '84, Green Beret
//   block 6 (256) sprite line buffer 1: same boards
//   block 7 (2K)  Time Pilot board 8000-8FFF RAM (Power Surge / Bikkuri Card / Chance Kun) | tile line buffers (Green Beret)
//   block 8 (1K)  sound board RAM: Time Pilot sound board (also behind the Jungler board), Juno First, Gyruss, Circus Charlie,
//                 TP '84
//   Jungler board: blocks 0-7 (block map in the board file), block 8 stays with the Time Pilot sound board
//   Mikie, Kicker, Mega Zone, Pandora's Palace, Ping-Pong, Track & Field, Super Basketball, Yie Ar Kung-Fu: the board
//   drives all nine blocks (block map in the board file)
localparam int RAM_BLOCKS = 9;

ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] tp_pr_i, po_pr_i, rr_pr_i, tk_pr_i, gy_pr_i, cc_pr_i, t8_pr_i, gb_pr_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] mk_pr_i, sl_pr_i, mz_pr_i, pd_pr_i, pg_pr_i, tf_pr_i, sb_pr_i, ye_pr_i, hs_pr_i, jb_pr_i, fz_pr_i, jg_pr_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] tps_pr_i, jf_pr_i, gys_pr_i, ccs_pr_i, t8s_pr_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] brd_pr_i, snd_pr_i, pool_i;
ram_pool_pkg::pram_o_t [RAM_BLOCKS-1:0] pool_o;

assign brd_pr_i = is_jg ? jg_pr_i : is_hs ? hs_pr_i : is_jb ? jb_pr_i : is_fz ? fz_pr_i : is_tf ? tf_pr_i : is_sb ? sb_pr_i : is_ye ? ye_pr_i :
                  is_mk ? mk_pr_i : is_sl ? sl_pr_i : is_mz ? mz_pr_i : is_pd ? pd_pr_i : is_pg ? pg_pr_i :
                  is_gb ? gb_pr_i : is_t8 ? t8_pr_i : is_cc ? cc_pr_i : is_gy ? gy_pr_i : is_tk ? tk_pr_i : is_rr ? rr_pr_i : is_po ? po_pr_i : tp_pr_i;
assign snd_pr_i = is_jf ? jf_pr_i : is_gy ? gys_pr_i : is_cc ? ccs_pr_i : is_t8 ? t8s_pr_i : tps_pr_i;
// Battery RAM: Track & Field / Yie Ar Kung-Fu conversion (2800-2FFF), Reaktor (AC00-AFFF at 000-3FF) and Hyper Sports /
// Road Fighter (3800-3FFF) keep it in block 4 and leave
// its port B to the core. The ROM download clears
// it (a game with no .nvm yet starts from zeros), the index-4 download loads the .nvm, nvram.v reads it to save.
ram_pool_pkg::pram_i_t nv_pr_i;
always_comb begin
    nv_pr_i = brd_pr_i[4];
    if (is_tf || is_hs || ioctl_wr0 || nv_dl) begin
        nv_pr_i.b_addr = {5'd0, (ioctl_wr0 || nv_dl) ? ioctl_addr[10:0] : nv_a};
        nv_pr_i.b_d    = nv_dl ? ioctl_dout : 8'd0;
        nv_pr_i.b_we   = ioctl_wr0 || nv_dl;
    end
end
assign pool_i[3:0] = brd_pr_i[3:0];
assign pool_i[4]   = nv_pr_i;
assign pool_i[7:5] = brd_pr_i[7:5];
assign nv_q        = pool_o[4].b_q;
assign pool_i[8]   = is_qa ? brd_pr_i[8] : snd_pr_i[8];

function automatic int ram_aw(input int n);
    ram_aw = n == 0 ? 12 : (n == 5 || n == 6) ? 8 : n == 8 ? 10 : 11;
endfunction

genvar pn;
generate
    for (pn = 0; pn < RAM_BLOCKS; pn = pn + 1) begin : rpool
        localparam int AW = ram_aw(pn);
        dpram_dc #(.widthad_a(AW)) ram
        (
            .clock_a(clk), .address_a(pool_i[pn].a_addr[AW-1:0]), .data_a(pool_i[pn].a_d), .wren_a(pool_i[pn].a_we),
            .q_a(pool_o[pn].a_q),
            .clock_b(clk), .address_b(pool_i[pn].b_addr[AW-1:0]), .data_b(pool_i[pn].b_d), .wren_b(pool_i[pn].b_we),
            .q_b(pool_o[pn].b_q)
        );
    end
endgenerate

/////////////////////////////  Shared RAM: frame buffers (10-bit)  /////////////////////////////

// bmp_ram: Tutankham / Juno First bitmap | Time Pilot CRT Flip frame buffer A; fbb0-2: Time Pilot frame buffer B
logic [14:0] tk_bmp_aa, tk_bmp_ba, tp_fba_wa, tp_fba_ra;
logic  [7:0] tk_bmp_ad;
logic        tk_bmp_we, tp_fba_we;
logic  [9:0] tp_fba_wd, bmp_qa, bmp_qb;
dpram_dc #(.widthad_a(15), .width_a(10)) bmp_ram
(
    .clock_a(clk), .address_a(is_tk ? tk_bmp_aa : tp_fba_wa), .data_a(is_tk ? {2'b00, tk_bmp_ad} : tp_fba_wd),
    .wren_a(is_tk ? tk_bmp_we : tp_fba_we & is_tp), .q_a(bmp_qa),
    .clock_b(clk), .address_b(is_tk ? tk_bmp_ba : tp_fba_ra), .q_b(bmp_qb)
);

logic [14:0] tp_fbb_wa, tp_fbb_ra;
logic  [9:0] tp_fbb_wd, fbb_q0, fbb_q1, fbb_q2;
logic        tp_fbb_we;
dpram_dc #(.widthad_a(14), .width_a(10)) fbb0
(
    .clock_a(clk), .address_a(tp_fbb_wa[13:0]), .data_a(tp_fbb_wd), .wren_a(tp_fbb_we & ~tp_fbb_wa[14]),
    .clock_b(clk), .address_b(tp_fbb_ra[13:0]), .q_b(fbb_q0)
);
dpram_dc #(.widthad_a(13), .width_a(10)) fbb1
(
    .clock_a(clk), .address_a(tp_fbb_wa[12:0]), .data_a(tp_fbb_wd), .wren_a(tp_fbb_we & tp_fbb_wa[14:13] == 2'b10),
    .clock_b(clk), .address_b(tp_fbb_ra[12:0]), .q_b(fbb_q1)
);
dpram_dc #(.widthad_a(12), .width_a(10)) fbb2
(
    .clock_a(clk), .address_a(tp_fbb_wa[11:0]), .data_a(tp_fbb_wd), .wren_a(tp_fbb_we & tp_fbb_wa[14:12] == 3'b110),
    .clock_b(clk), .address_b(tp_fbb_ra[11:0]), .q_b(fbb_q2)
);
wire [9:0] tp_fbb_q = ~tp_fbb_ra[14] ? fbb_q0 : ~tp_fbb_ra[13] ? fbb_q1 : fbb_q2;

/////////////////////////////  Boards  /////////////////////////////

timeplt_board timeplt
(
    .clk(clk),
    .reset(reset | ~is_tp),
    .pause(pause),
    .sub(tp_sub),
    .ce_pix(tp_ce),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),

    .rom0_a(tp_r0a),
    .rom0_d(rom0_d),
    .rom1_a(tp_r1a),
    .rom1_d(rom1_d),
    .rom2_a(tp_r2a),
    .rom2_d(rom2_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(tp_r),
    .video_g(tp_g),
    .video_b(tp_b),
    .video_hs(tp_hs),
    .video_vs(tp_vs),
    .video_hblank(tp_hb),
    .video_vblank(tp_vb),

    .wd_reset(tp_wdr),
    .snd_latch(tp_latch),
    .snd_irq(tp_irq),
    .snd_mute(tp_mute),

    .z80_0_i(tp_z80_0_i),
    .z80_0_o(z80_0_o),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(tp_hs_d),
    .hs_write(hs_write & is_tp),

    .fba_wa(tp_fba_wa),
    .fba_wd(tp_fba_wd),
    .fba_we(tp_fba_we),
    .fba_ra(tp_fba_ra),
    .fba_q(bmp_qb),

    .pr_i(tp_pr_i),
    .pr_o(pool_o),
    .prom_lut_a(tp_prom_lut_a),
    .prom_lut_q(tp_prom_lut_q),
    .prom_pal0_a(tp_prom_pal0_a),
    .prom_pal0_q(w14_pal_q),
    .prom_pal1_a(tp_prom_pal1_a),
    .prom_pal1_q(tp_prom_pal1_q),
    .fbb_wa(tp_fbb_wa),
    .fbb_wd(tp_fbb_wd),
    .fbb_we(tp_fbb_we),
    .fbb_ra(tp_fbb_ra),
    .fbb_q(tp_fbb_q)
);

pooyan_board pooyan
(
    .clk(clk),
    .reset(reset | ~is_po),
    .pause(pause),
    .ce_pix(po_ce),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),

    .rom0_a(po_r0a),
    .rom0_d(rom0_d),
    .rom1_a(po_r1a),
    .rom1_d(rom1_d),
    .rom2_a(po_r2a),
    .rom2_d(rom2_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(po_r),
    .video_g(po_g),
    .video_b(po_b),
    .video_hs(po_hs),
    .video_vs(po_vs),
    .video_hblank(po_hb),
    .video_vblank(po_vb),

    .wd_reset(po_wdr),
    .snd_latch(po_latch),
    .snd_irq(po_irq),
    .snd_mute(po_mute),

    .z80_0_i(po_z80_0_i),
    .z80_0_o(z80_0_o),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(po_hs_d),
    .hs_write(hs_write & is_po),

    .pr_i(po_pr_i),
    .pr_o(pool_o),
    .prom_clut_a(po_prom_clut_a),
    .prom_clut_q(po_prom_clut_q),
    .prom_slut_a(po_prom_slut_a),
    .prom_slut_q(po_prom_slut_q),
    .prom_pal_a(po_prom_pal_a),
    .prom_pal_q(w14_pal_q)
);

rocnrope_board rocnrope
(
    .clk(clk),
    .reset(reset | ~is_rr),
    .pause(pause),
    .rom_dec(rom_dec),
    .ce_pix(rr_ce),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),
    .dsw2(coin),

    .rom0_a(rr_r0a),
    .rom0_d(rom0_d),
    .rom1_a(rr_r1a),
    .rom1_d(rom1_d),
    .rom2_a(rr_r2a),
    .rom2_d(rom2_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(rr_r),
    .video_g(rr_g),
    .video_b(rr_b),
    .video_hs(rr_hs),
    .video_vs(rr_vs),
    .video_hblank(rr_hb),
    .video_vblank(rr_vb),

    .wd_reset(rr_wdr),
    .snd_latch(rr_latch),
    .snd_irq(rr_irq),
    .snd_mute(rr_mute),

    .m6809_0_i(rr_m6809_0_i),
    .m6809_0_o(m6809_0_o),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(rr_hs_d),
    .hs_write(hs_write & is_rr),

    .pr_i(rr_pr_i),
    .pr_o(pool_o),
    .prom_slut_a(rr_prom_slut_a),
    .prom_slut_q(rr_prom_slut_q),
    .prom_clut_a(rr_prom_clut_a),
    .prom_clut_q(rr_prom_clut_q),
    .prom_pal_a(rr_prom_pal_a),
    .prom_pal_q(w20_pal_q)
);

tutankhm_board tutankhm
(
    .clk(clk),
    .k084_0_i(k084_0_i), .k084_0_o(k084_0_o),
    .reset(reset | ~is_tk),
    .pause(pause),
    .juno(is_jf),
    .ce_pix(tk_ce),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),

    .rom0_a(tk_r0a),
    .rom0_d(rom0_d),
    .rom1_a(tk_r1a),
    .rom1_d(rom1_d),
    .rom2_a(tk_r2a),
    .rom2_d(rom2_d),
    .blt_rom_a(blt_rom_a),
    .blt_rom_d(blt_rom_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(tk_r),
    .video_g(tk_g),
    .video_b(tk_b),
    .video_hs(tk_hs),
    .video_vs(tk_vs),
    .video_hblank(tk_hb),
    .video_vblank(tk_vb),

    .wd_reset(tk_wdr),
    .snd_latch(tk_latch),
    .snd_irq(tk_irq),
    .snd_mute(tk_mute),

    .m6809_0_i(tk_m6809_0_i),
    .m6809_0_o(m6809_0_o),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(tk_hs_d),
    .hs_write(hs_write & is_tk),

    .bmp_a_addr(tk_bmp_aa),
    .bmp_a_d(tk_bmp_ad),
    .bmp_a_we(tk_bmp_we),
    .bmp_a_q(bmp_qa[7:0]),
    .bmp_b_addr(tk_bmp_ba),
    .bmp_b_q(bmp_qb[7:0]),

    .pr_i(tk_pr_i),
    .pr_o(pool_o)
);

logic        qa_ce, qa_hs, qa_vs, qa_hb, qa_vb;
logic  [7:0] qa_r, qa_g, qa_b, qa_hs_d;
always_comb begin
    {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {pg_ce, pg_hs, pg_vs, pg_hb, pg_vb, pg_r, pg_g, pg_b, pg_hs_d};
    if (is_mk) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {mk_ce, mk_hs, mk_vs, mk_hb, mk_vb, mk_r, mk_g, mk_b, mk_hs_d};
    if (is_sl) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {sl_ce, sl_hs, sl_vs, sl_hb, sl_vb, sl_r, sl_g, sl_b, sl_hs_d};
    if (is_mz) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {mz_ce, mz_hs, mz_vs, mz_hb, mz_vb, mz_r, mz_g, mz_b, mz_hs_d};
    if (is_pd) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {pd_ce, pd_hs, pd_vs, pd_hb, pd_vb, pd_r, pd_g, pd_b, pd_hs_d};
    if (is_tf) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {tf_ce, tf_hs, tf_vs, tf_hb, tf_vb, tf_r, tf_g, tf_b, tf_hs_d};
    if (is_sb) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {sb_ce, sb_hs, sb_vs, sb_hb, sb_vb, sb_r, sb_g, sb_b, sb_hs_d};
    if (is_ye) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {ye_ce, ye_hs, ye_vs, ye_hb, ye_vb, ye_r, ye_g, ye_b, ye_hs_d};
    if (is_hs) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {hs_ce, hs_hs, hs_vs, hs_hb, hs_vb, hs_r, hs_g, hs_b, hs_hs_d};
    if (is_jb) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {jb_ce, jb_hs, jb_vs, jb_hb, jb_vb, jb_r, jb_g, jb_b, jb_hs_d};
    if (is_fz) {qa_ce, qa_hs, qa_vs, qa_hb, qa_vb, qa_r, qa_g, qa_b, qa_hs_d} = {fz_ce, fz_hs, fz_vs, fz_hb, fz_vb, fz_r, fz_g, fz_b, fz_hs_d};
end

assign ce_pix       = is_jg ? jg_ce   : is_qa ? qa_ce   : is_gb ? gb_ce   : is_t8 ? t8_ce   : is_cc ? cc_ce   : is_gy ? gy_ce   : is_tk ? tk_ce   : is_rr ? rr_ce   : is_po ? po_ce   : tp_ce;
assign video_r      = is_jg ? jg_r    : is_qa ? qa_r    : is_gb ? gb_r    : is_t8 ? t8_r    : is_cc ? cc_r    : is_gy ? gy_r    : is_tk ? tk_r    : is_rr ? rr_r    : is_po ? po_r    : tp_r;
assign video_g      = is_jg ? jg_g    : is_qa ? qa_g    : is_gb ? gb_g    : is_t8 ? t8_g    : is_cc ? cc_g    : is_gy ? gy_g    : is_tk ? tk_g    : is_rr ? rr_g    : is_po ? po_g    : tp_g;
assign video_b      = is_jg ? jg_b    : is_qa ? qa_b    : is_gb ? gb_b    : is_t8 ? t8_b    : is_cc ? cc_b    : is_gy ? gy_b    : is_tk ? tk_b    : is_rr ? rr_b    : is_po ? po_b    : tp_b;
assign video_hs     = is_jg ? jg_hs   : is_qa ? qa_hs   : is_gb ? gb_hs   : is_t8 ? t8_hs   : is_cc ? cc_hs   : is_gy ? gy_hs   : is_tk ? tk_hs   : is_rr ? rr_hs   : is_po ? po_hs   : tp_hs;
assign video_vs     = is_jg ? jg_vs   : is_qa ? qa_vs   : is_gb ? gb_vs   : is_t8 ? t8_vs   : is_cc ? cc_vs   : is_gy ? gy_vs   : is_tk ? tk_vs   : is_rr ? rr_vs   : is_po ? po_vs   : tp_vs;
assign video_hblank = is_jg ? jg_hb   : is_qa ? qa_hb   : is_gb ? gb_hb   : is_t8 ? t8_hb   : is_cc ? cc_hb   : is_gy ? gy_hb   : is_tk ? tk_hb   : is_rr ? rr_hb   : is_po ? po_hb   : tp_hb;
assign video_vblank = is_jg ? jg_vb   : is_qa ? qa_vb   : is_gb ? gb_vb   : is_t8 ? t8_vb   : is_cc ? cc_vb   : is_gy ? gy_vb   : is_tk ? tk_vb   : is_rr ? rr_vb   : is_po ? po_vb   : tp_vb;
assign hs_data_out  = is_jg ? jg_hs_d : is_qa ? qa_hs_d : is_gb ? gb_hs_d : is_t8 ? t8_hs_d : is_cc ? cc_hs_d : is_gy ? gy_hs_d : is_tk ? tk_hs_d : is_rr ? rr_hs_d : is_po ? po_hs_d : tp_hs_d;

gyruss_board gyruss
(
    .clk(clk),
    .reset(reset | ~is_gy),
    .pause(pause),
    .ce_pix(gy_ce),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),
    .dsw2(coin),

    .rom0_a(gy_r0a),
    .rom0_d(rom0_d),
    .rom0b_a(gy_r0b_a),
    .rom0b_d(rom0b_d),
    .rom1_a(gy_r1a),
    .rom1_d(rom1_d),
    .rom2_a(gy_r2a),
    .rom2_d(rom2_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(gy_r),
    .video_g(gy_g),
    .video_b(gy_b),
    .video_hs(gy_hs),
    .video_vs(gy_vs),
    .video_hblank(gy_hb),
    .video_vblank(gy_vb),

    .wd_reset(gy_wdr),
    .snd_latch(gy_latch),
    .snd_irq(gy_irq),

    .z80_0_i(gy_z80_0_i),
    .z80_0_o(z80_0_o),
    .m6809_0_i(gy_m6809_0_i),
    .m6809_0_o(m6809_0_o),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(gy_hs_d),
    .hs_write(hs_write & is_gy),

    .pr_i(gy_pr_i),
    .pr_o(pool_o),
    .prom_lut_a(gy_prom_lut_a),
    .prom_lut_q(gy_prom_lut_q),
    .prom_pal_a(gy_prom_pal_a),
    .prom_pal_q(w20_pal_q)
);

/////////////////////////////  Boards: Time Pilot sound board  /////////////////////////////

assign sdr_addr = {3'd0, tc_rom_addr};

logic signed [15:0] tp_audio, jf_audio;

timeplt_sound sound
(
    .clk(clk),
    .reset(reset | is_jf | is_gy | is_cc | is_t8 | is_gb | is_qa | tp_wdr | po_wdr | rr_wdr | tk_wdr | jg_wdr),
    .pause(pause),
    .rom_a(snd_rom_a),
    .rom_q(snd_rom_d),
    .loco(is_jg),
    .latch(is_jg ? jg_latch : is_tk ? tk_latch : is_rr ? rr_latch : is_po ? po_latch : tp_latch),
    .irq_trig(is_jg ? jg_irq : is_tk ? tk_irq : is_rr ? rr_irq : is_po ? po_irq : tp_irq),
    .mute(is_jg ? jg_mute : is_tk ? tk_mute : is_rr ? rr_mute : is_po ? po_mute : tp_mute),
    .tc_en(variant == 8'd5),
    .tc8830f_0_i(tc8830f_0_i),
    .tc8830f_0_o(tc8830f_0_o),
    .z80_1_i(tp_z80_1_i),
    .z80_1_o(z80_1_o),
    .ay_i(tp_ay_i),
    .ay_o(ay_o[1:0]),
    .audio(tp_audio),
    .pr_i(tps_pr_i),
    .pr_o(pool_o)
);

/////////////////////////////  Boards: Juno First sound board  /////////////////////////////

junofrst_sound jf_sound
(
    .clk(clk),
    .reset(reset | ~is_jf | tk_wdr),
    .pause(pause),
    .rom3_a(jf_r3a),
    .rom3_d(rom3_d),
    .mcu_rom_a(jf_mcu_a),
    .mcu_rom_d(jf_mcu_d),
    .latch(tk_latch),
    .irq_trig(tk_irq),
    .mute(tk_mute),
    .z80_1_i(jf_z80_1_i),
    .z80_1_o(z80_1_o),
    .ay_i(jf_ay_i),
    .ay_o(ay_o[0:0]),
    .mcs48_0_i(jf_mcs48_0_i),
    .mcs48_0_o(mcs48_0_o),
    .audio(jf_audio),
    .pr_i(jf_pr_i),
    .pr_o(pool_o)
);

/////////////////////////////  Boards: Gyruss sound board (stereo)  /////////////////////////////

logic signed [15:0] gy_audio_l, gy_audio_r;

gyruss_sound gy_sound
(
    .clk(clk),
    .reset(reset | ~is_gy | gy_wdr),
    .pause(pause),
    .z80_rom_a(gy_r2b_a),
    .z80_rom_d(rom2b_d),
    .mcu_rom_a(gy_r1b_a),
    .mcu_rom_d(rom1b_d),
    .latch(gy_latch),
    .irq_trig(gy_irq),
    .z80_1_i(gy_z80_1_i),
    .z80_1_o(z80_1_o),
    .ay_i(gy_ay_i),
    .ay_o(ay_o),
    .mcs48_0_i(gy_mcs48_0_i),
    .mcs48_0_o(mcs48_0_o),
    .audio_l(gy_audio_l),
    .audio_r(gy_audio_r),
    .pr_i(gys_pr_i),
    .pr_o(pool_o)
);

/////////////////////////////  Boards: Circus Charlie  /////////////////////////////

circusc_board circusc
(
    .clk(clk),
    .reset(reset | ~is_cc),
    .pause(pause),
    .ce_pix(cc_ce),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),

    .rom0_a(cc_r0a),
    .rom0_d(rom0_d),
    .rom1_a(cc_r1a),
    .rom1_d(rom1_d),
    .rom2_a(cc_r2a),
    .rom2_d(rom2_d),
    .rom3_a(cc_r3a),
    .rom3_d(rom3_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(cc_r),
    .video_g(cc_g),
    .video_b(cc_b),
    .video_hs(cc_hs),
    .video_vs(cc_vs),
    .video_hblank(cc_hb),
    .video_vblank(cc_vb),

    .snd_latch(cc_latch),
    .snd_irq(cc_irq),

    .m6809_0_i(cc_m6809_0_i),
    .m6809_0_o(m6809_0_o),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(cc_hs_d),
    .hs_write(hs_write & is_cc),

    .pr_i(cc_pr_i),
    .pr_o(pool_o),
    .prom_slut_a(cc_prom_slut_a),
    .prom_slut_q(cc_prom_slut_q),
    .prom_clut_a(cc_prom_clut_a),
    .prom_clut_q(cc_prom_clut_q),
    .prom_pal_a(cc_prom_pal_a),
    .prom_pal_q(cc_prom_pal_q)
);

logic signed [15:0] cc_audio;

circusc_sound cc_sound
(
    .clk(clk),
    .reset(reset | ~is_cc),
    .pause(pause),
    .z80_rom_a(cc_r2b_a),
    .z80_rom_d(rom2b_d),
    .latch(cc_latch),
    .irq_trig(cc_irq),
    .z80_1_i(cc_z80_1_i),
    .z80_1_o(z80_1_o),
    .sn76489_i(cc_sn76489_i),
    .sn76489_o(sn76489_o[1:0]),
    .audio(cc_audio),
    .pr_i(ccs_pr_i),
    .pr_o(pool_o)
);

/////////////////////////////  Boards: Time Pilot '84  /////////////////////////////

tp84_board tp84
(
    .clk(clk),
    .reset(reset | ~is_t8),
    .pause(pause),
    .b84(variant == 8'd11),
    .ce_pix(t8_ce),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),

    .rom0_a(t8_r0a),
    .rom0_d(rom0_d),
    .rom0b_a(t8_r0b_a),
    .rom0b_d(rom0b_d),
    .rom1_a(t8_r1a),
    .rom1_d(rom1_d),
    .rom2_a(t8_r2a),
    .rom2_d(rom2_d),
    .rom3_a(t8_r3a),
    .rom3_d(rom3_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(t8_r),
    .video_g(t8_g),
    .video_b(t8_b),
    .video_hs(t8_hs),
    .video_vs(t8_vs),
    .video_hblank(t8_hb),
    .video_vblank(t8_vb),

    .snd_latch(t8_latch),
    .snd_irq(t8_irq),

    .m6809_0_i(t8_m6809_0_i),
    .m6809_0_o(m6809_0_o),
    .m6809_1_i(t8_m6809_1_i),
    .m6809_1_o(m6809_1_o),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(t8_hs_d),
    .hs_write(hs_write & is_t8),

    .pr_i(t8_pr_i),
    .pr_o(pool_o),
    .prom_r_a(t8_prom_r_a),
    .prom_r_q(t8_prom_r_q),
    .prom_g_a(t8_prom_g_a),
    .prom_g_q(t8_prom_g_q),
    .prom_b_a(t8_prom_b_a),
    .prom_b_q(t8_prom_b_q),
    .prom_clut_a(t8_prom_clut_a),
    .prom_clut_q(t8_prom_clut_q),
    .prom_slut_a(t8_prom_slut_a),
    .prom_slut_q(t8_prom_slut_q)
);

logic signed [15:0] t8_audio;

tp84_sound t8_sound
(
    .clk(clk),
    .reset(reset | ~is_t8),
    .pause(pause),
    .z80_rom_a(t8_r2b_a),
    .z80_rom_d(rom2b_d),
    .latch(t8_latch),
    .irq_trig(t8_irq),
    .z80_1_i(t8_z80_1_i),
    .z80_1_o(z80_1_o),
    .sn76489_i(t8_sn76489_i),
    .sn76489_o(sn76489_o),
    .audio(t8_audio),
    .pr_i(t8s_pr_i),
    .pr_o(pool_o)
);

/////////////////////////////  Boards: Green Beret  /////////////////////////////

logic signed [15:0] gb_audio;

gberet_board gberet
(
    .clk(clk),
    .reset(reset | ~is_gb),
    .pause(pause),
    .ce_pix(gb_ce),
    .mg(is_mg),
    .drom_en(gb_drom_en),
    .drom_a(gb_drom_a),
    .drom_q(ddr_q),
    .drom_rdy(ddr_rdy),

    .in0(in0),
    .in1(in1),
    .in2(in2),
    .dsw0(dsw0),
    .dsw1(dsw1),
    .dsw2(coin),

    .rom1_a(gb_r1a),
    .rom1_d(rom1_d),
    .rom2_a(gb_r2a),
    .rom2_d(rom2_d),
    .rom4_a(gb_r4a),
    .rom4_d(rom4_d),

    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),

    .video_r(gb_r),
    .video_g(gb_g),
    .video_b(gb_b),
    .video_hs(gb_hs),
    .video_vs(gb_vs),
    .video_hblank(gb_hb),
    .video_vblank(gb_vb),

    .z80_0_i(gb_z80_0_i),
    .z80_0_o(z80_0_o),
    .sn76489_i(gb_sn76489_i),
    .sn76489_o(sn76489_o[0]),

    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(gb_hs_d),
    .hs_write(hs_write & is_gb),

    .pr_i(gb_pr_i),
    .pr_o(pool_o),
    .prom_clut_a(gb_prom_clut_a),
    .prom_clut_q(cc_prom_clut_q),
    .prom_slut_a(gb_prom_slut_a),
    .prom_slut_q(cc_prom_slut_q),
    .prom_pal_a(gb_prom_pal_a),
    .prom_pal_q(cc_prom_pal_q),

    .audio(gb_audio)
);

/////////////////////////////  Boards: Mikie  /////////////////////////////

logic signed [15:0] mk_audio;

mikie_board mikie
(
    .clk(clk), .reset(reset | ~is_mk), .pause(pause), .ce_pix(mk_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom1_a(mk_r1a), .rom1_d(rom1_d), .rom2_a(mk_r2a), .rom2_d(rom2_d),
    .rom2b_a(mk_r2b_a), .rom2b_d(rom2b_d), .rom4_a(mk_r4a), .rom4_d(rom4_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(mk_r), .video_g(mk_g), .video_b(mk_b), .video_hs(mk_hs), .video_vs(mk_vs), .video_hblank(mk_hb), .video_vblank(mk_vb),
    .m6809_0_i(mk_m6809_0_i), .m6809_0_o(m6809_0_o), .z80_1_i(mk_z80_1_i), .z80_1_o(z80_1_o),
    .sn76489_i(mk_sn76489_i), .sn76489_o(sn76489_o[1:0]),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(mk_hs_d), .hs_write(hs_write & is_mk),
    .pr_i(mk_pr_i), .pr_o(pool_o),
    .prom_r_a(mk_prom_r_a), .prom_r_q(t8_prom_r_q), .prom_g_a(mk_prom_g_a), .prom_g_q(t8_prom_g_q),
    .prom_b_a(mk_prom_b_a), .prom_b_q(t8_prom_b_q), .prom_clut_a(mk_prom_clut_a), .prom_clut_q(t8_prom_clut_q),
    .prom_slut_a(mk_prom_slut_a), .prom_slut_q(t8_prom_slut_q),
    .audio(mk_audio)
);

/////////////////////////////  Boards: Kicker / Shao-lin's Road  /////////////////////////////

logic signed [15:0] sl_audio;

shaolins_board shaolins
(
    .clk(clk), .reset(reset | ~is_sl), .pause(pause), .ce_pix(sl_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(sl_r0a), .rom0_d(rom0_d), .rom1_a(sl_r1a), .rom1_d(rom1_d), .rom2_a(sl_r2a), .rom2_d(rom2_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(sl_r), .video_g(sl_g), .video_b(sl_b), .video_hs(sl_hs), .video_vs(sl_vs), .video_hblank(sl_hb), .video_vblank(sl_vb),
    .m6809_0_i(sl_m6809_0_i), .m6809_0_o(m6809_0_o),
    .sn76489_i(sl_sn76489_i), .sn76489_o(sn76489_o[1:0]),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(sl_hs_d), .hs_write(hs_write & is_sl),
    .pr_i(sl_pr_i), .pr_o(pool_o),
    .prom_r_a(sl_prom_r_a), .prom_r_q(t8_prom_r_q), .prom_g_a(sl_prom_g_a), .prom_g_q(t8_prom_g_q),
    .prom_b_a(sl_prom_b_a), .prom_b_q(t8_prom_b_q), .prom_clut_a(sl_prom_clut_a), .prom_clut_q(t8_prom_clut_q),
    .prom_slut_a(sl_prom_slut_a), .prom_slut_q(t8_prom_slut_q),
    .audio(sl_audio)
);

/////////////////////////////  Boards: Mega Zone  /////////////////////////////

logic signed [15:0] mz_audio;

megazone_board megazone
(
    .clk(clk), .reset(reset | ~is_mz), .pause(pause), .ce_pix(mz_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(mz_r0a), .rom0_d(rom0_d), .rom1_a(mz_r1a), .rom1_d(rom1_d), .rom2_a(mz_r2a), .rom2_d(rom2_d),
    .rom2b_a(mz_r2b_a), .rom2b_d(rom2b_d), .mcu_rom_a(mz_mcu_a), .mcu_rom_d(jf_mcu_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(mz_r), .video_g(mz_g), .video_b(mz_b), .video_hs(mz_hs), .video_vs(mz_vs), .video_hblank(mz_hb), .video_vblank(mz_vb),
    .m6809_0_i(mz_m6809_0_i), .m6809_0_o(m6809_0_o), .z80_1_i(mz_z80_1_i), .z80_1_o(z80_1_o),
    .mcs48_0_i(mz_mcs48_0_i), .mcs48_0_o(mcs48_0_o), .ay_i(mz_ay_i), .ay_o(ay_o[0]),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(mz_hs_d), .hs_write(hs_write & is_mz),
    .pr_i(mz_pr_i), .pr_o(pool_o),
    .prom_pal_a(mz_prom_pal_a), .prom_pal_q(cc_prom_pal_q),
    .prom_clut_a(mz_prom_clut_a), .prom_clut_q(cc_prom_slut_q),       // char LUT at 24120
    .prom_slut_a(mz_prom_slut_a), .prom_slut_q(cc_prom_clut_q),       // sprite LUT at 24020
    .audio(mz_audio)
);

/////////////////////////////  Boards: Pandora's Palace  /////////////////////////////

logic signed [15:0] pd_audio;

pandoras_board pandoras
(
    .clk(clk), .reset(reset | ~is_pd), .pause(pause), .ce_pix(pd_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(pd_r0a), .rom0_d(rom0_d), .rom0b_a(pd_r0b_a), .rom0b_d(rom0b_d), .rom1_a(pd_r1a), .rom1_d(rom1_d),
    .rom2_a(pd_r2a), .rom2_d(rom2_d), .rom2b_a(pd_r2b_a), .rom2b_d(rom2b_d), .mcu_rom_a(pd_mcu_a), .mcu_rom_d(jf_mcu_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(pd_r), .video_g(pd_g), .video_b(pd_b), .video_hs(pd_hs), .video_vs(pd_vs), .video_hblank(pd_hb), .video_vblank(pd_vb),
    .m6809_0_i(pd_m6809_0_i), .m6809_0_o(m6809_0_o), .m6809_1_i(pd_m6809_1_i), .m6809_1_o(m6809_1_o),
    .z80_1_i(pd_z80_1_i), .z80_1_o(z80_1_o), .mcs48_0_i(pd_mcs48_0_i), .mcs48_0_o(mcs48_0_o), .ay_i(pd_ay_i), .ay_o(ay_o[0]),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(pd_hs_d), .hs_write(hs_write & is_pd),
    .pr_i(pd_pr_i), .pr_o(pool_o),
    .prom_pal_a(pd_prom_pal_a), .prom_pal_q(cc_prom_pal_q),
    .prom_clut_a(pd_prom_clut_a), .prom_clut_q(cc_prom_slut_q),       // char LUT at 24120
    .prom_slut_a(pd_prom_slut_a), .prom_slut_q(cc_prom_clut_q),       // sprite LUT at 24020
    .audio(pd_audio)
);

/////////////////////////////  Boards: Konami's Ping-Pong  /////////////////////////////

logic signed [15:0] pg_audio;

pingpong_board pingpong
(
    .clk(clk), .reset(reset | ~is_pg), .pause(pause), .ce_pix(pg_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(pg_r0a), .rom0_d(rom0_d), .rom1_a(pg_r1a), .rom1_d(rom1_d), .rom2_a(pg_r2a), .rom2_d(rom2_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(pg_r), .video_g(pg_g), .video_b(pg_b), .video_hs(pg_hs), .video_vs(pg_vs), .video_hblank(pg_hb), .video_vblank(pg_vb),
    .z80_0_i(pg_z80_0_i), .z80_0_o(z80_0_o), .sn76489_i(pg_sn76489_i), .sn76489_o(sn76489_o[0]),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(pg_hs_d), .hs_write(hs_write & is_pg),
    .pr_i(pg_pr_i), .pr_o(pool_o),
    .prom_pal_a(pg_prom_pal_a), .prom_pal_q(cc_prom_pal_q),
    .prom_clut_a(pg_prom_clut_a), .prom_clut_q(cc_prom_clut_q),       // char LUT at 24020
    .prom_slut_a(pg_prom_slut_a), .prom_slut_q(cc_prom_slut_q),       // sprite LUT at 24120
    .audio(pg_audio)
);

/////////////////////////////  Boards: Track & Field / Hyper Olympic, Yie Ar Kung-Fu conversion, Reaktor  /////////////////////////////

logic signed [15:0] tf_audio;

trackfld_board trackfld
(
    .clk(clk), .reset(reset | ~is_tf), .pause(pause), .ce_pix(tf_ce), .game(tf_game), .rom_dec(rom_dec),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(tf_r0a), .rom0_d(rom0_d), .rom2_a(tf_r2a), .rom2_d(rom2_d), .rom2b_a(tf_r2b_a), .rom2b_d(rom2b_d),
    .rom4_a(tf_r4a), .rom4_d(rom4_d), .vlm_rom_a(tf_vlm_a), .vlm_rom_d(vlm_rom_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(tf_r), .video_g(tf_g), .video_b(tf_b), .video_hs(tf_hs), .video_vs(tf_vs), .video_hblank(tf_hb), .video_vblank(tf_vb),
    .m6809_0_i(tf_m6809_0_i), .m6809_0_o(m6809_0_o), .z80_0_i(tf_z80_0_i), .z80_0_o(z80_0_o), .z80_1_i(tf_z80_1_i), .z80_1_o(z80_1_o),
    .sn76489_i(tf_sn76489_i), .sn76489_o(sn76489_o[0]), .vlm_i(tf_vlm_i), .vlm_o(vlm_0_o),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(tf_hs_d), .hs_write(hs_write & is_tf),
    .pr_i(tf_pr_i), .pr_o(pool_o),
    .prom_pal_a(tf_prom_pal_a), .prom_pal_q(cc_prom_pal_q),
    .prom_clut_a(tf_prom_clut_a), .prom_clut_q(cc_prom_slut_q),       // char LUT at 24120
    .prom_slut_a(tf_prom_slut_a), .prom_slut_q(cc_prom_clut_q),       // sprite LUT at 24020
    .audio(tf_audio)
);

/////////////////////////////  Boards: Super Basketball  /////////////////////////////

logic signed [15:0] sb_audio;

sbasketb_board sbasketb
(
    .clk(clk), .reset(reset | ~is_sb), .pause(pause), .ce_pix(sb_ce), .rom_dec(rom_dec),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(sb_r0a), .rom0_d(rom0_d), .rom2_a(sb_r2a), .rom2_d(rom2_d), .rom2b_a(sb_r2b_a), .rom2b_d(rom2b_d),
    .rom4_a(sb_r4a), .rom4_d(rom4_d), .vlm_rom_a(sb_vlm_a), .vlm_rom_d(vlm_rom_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(sb_r), .video_g(sb_g), .video_b(sb_b), .video_hs(sb_hs), .video_vs(sb_vs), .video_hblank(sb_hb), .video_vblank(sb_vb),
    .m6809_0_i(sb_m6809_0_i), .m6809_0_o(m6809_0_o), .z80_1_i(sb_z80_1_i), .z80_1_o(z80_1_o),
    .sn76489_i(sb_sn76489_i), .sn76489_o(sn76489_o[0]), .vlm_i(sb_vlm_i), .vlm_o(vlm_0_o),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(sb_hs_d), .hs_write(hs_write & is_sb),
    .pr_i(sb_pr_i), .pr_o(pool_o),
    .prom_r_a(sb_prom_r_a), .prom_r_q(t8_prom_r_q), .prom_g_a(sb_prom_g_a), .prom_g_q(t8_prom_g_q),
    .prom_b_a(sb_prom_b_a), .prom_b_q(t8_prom_b_q), .prom_clut_a(sb_prom_clut_a), .prom_clut_q(t8_prom_clut_q),
    .prom_slut_a(sb_prom_slut_a), .prom_slut_q(t8_prom_slut_q),
    .audio(sb_audio)
);

/////////////////////////////  Boards: Yie Ar Kung-Fu  /////////////////////////////

logic signed [15:0] ye_audio;

yiear_board yiear
(
    .clk(clk), .reset(reset | ~is_ye), .pause(pause), .ce_pix(ye_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(ye_r0a), .rom0_d(rom0_d), .rom2_a(ye_r2a), .rom2_d(rom2_d), .rom4_a(ye_r4a), .rom4_d(rom4_d),
    .vlm_rom_a(ye_vlm_a), .vlm_rom_d(vlm_rom_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(ye_r), .video_g(ye_g), .video_b(ye_b), .video_hs(ye_hs), .video_vs(ye_vs), .video_hblank(ye_hb), .video_vblank(ye_vb),
    .m6809_0_i(ye_m6809_0_i), .m6809_0_o(m6809_0_o),
    .sn76489_i(ye_sn76489_i), .sn76489_o(sn76489_o[0]), .vlm_i(ye_vlm_i), .vlm_o(vlm_0_o),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(ye_hs_d), .hs_write(hs_write & is_ye),
    .pr_i(ye_pr_i), .pr_o(pool_o),
    .prom_pal_a(ye_prom_pal_a), .prom_pal_q(cc_prom_pal_q),
    .audio(ye_audio)
);

/////////////////////////////  Boards: Hyper Sports / Hyper Olympic '84, Road Fighter  /////////////////////////////

logic signed [15:0] hs_audio;

hyperspt_board hyperspt
(
    .clk(clk), .reset(reset | ~is_hs), .pause(pause), .ce_pix(hs_ce), .rom_dec(rom_dec), .roadf(is_rf),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom2_a(hs_r2a), .rom2_d(rom2_d), .rom0b_a(hs_r0b_a), .rom0b_d(rom0b_d), .rom4_a(hs_r4a), .rom4_d(rom4_d),
    .vlm_rom_a(hs_vlm_a), .vlm_rom_d(vlm_rom_d),
    .drom_en(hs_drom_en), .drom_a(hs_drom_a), .drom_q(ddr_q), .drom_rdy(ddr_rdy),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(hs_r), .video_g(hs_g), .video_b(hs_b), .video_hs(hs_hs), .video_vs(hs_vs), .video_hblank(hs_hb), .video_vblank(hs_vb),
    .m6809_0_i(hs_m6809_0_i), .m6809_0_o(m6809_0_o), .z80_1_i(hs_z80_1_i), .z80_1_o(z80_1_o),
    .sn76489_i(hs_sn76489_i), .sn76489_o(sn76489_o[0]), .vlm_i(hs_vlm_i), .vlm_o(vlm_0_o),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(hs_hs_d), .hs_write(hs_write & is_hs),
    .pr_i(hs_pr_i), .pr_o(pool_o),
    .prom_pal_a(hs_prom_pal_a), .prom_pal_q(cc_prom_pal_q),
    .prom_clut_a(hs_prom_clut_a), .prom_clut_q(cc_prom_slut_q),       // char LUT at 24120
    .prom_slut_a(hs_prom_slut_a), .prom_slut_q(cc_prom_clut_q),       // sprite LUT at 24020
    .audio(hs_audio)
);

/////////////////////////////  Boards: Jail Break / Manhattan 24 Bunsyo  /////////////////////////////

logic signed [15:0] jb_audio;

jailbrek_board jailbrek
(
    .clk(clk), .reset(reset | ~is_jb), .pause(pause), .ce_pix(jb_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(jb_r0a), .rom0_d(rom0_d), .rom4_a(jb_r4a), .rom4_d(rom4_d), .vlm_rom_a(jb_vlm_a), .vlm_rom_d(vlm_rom_d),
    .drom_en(jb_drom_en), .drom_a(jb_drom_a), .drom_q(ddr_q), .drom_rdy(ddr_rdy),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(jb_r), .video_g(jb_g), .video_b(jb_b), .video_hs(jb_hs), .video_vs(jb_vs), .video_hblank(jb_hb), .video_vblank(jb_vb),
    .m6809_0_i(jb_m6809_0_i), .m6809_0_o(m6809_0_o),
    .sn76489_i(jb_sn76489_i), .sn76489_o(sn76489_o[0]), .vlm_i(jb_vlm_i), .vlm_o(vlm_0_o),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(jb_hs_d), .hs_write(hs_write & is_jb),
    .pr_i(jb_pr_i), .pr_o(pool_o),
    .prom_rg_a(jb_prom_rg_a), .prom_rg_q(t8_prom_r_q), .prom_bl_a(jb_prom_bl_a), .prom_bl_q(t8_prom_g_q),
    .prom_clut_a(jb_prom_clut_a), .prom_clut_q(t8_prom_clut_q), .prom_slut_a(jb_prom_slut_a), .prom_slut_q(t8_prom_slut_q),
    .audio(jb_audio)
);

/////////////////////////////  Boards: Finalizer  /////////////////////////////

logic signed [15:0] fz_audio;

finalizr_board finalizr
(
    .clk(clk), .reset(reset | ~is_fz), .pause(pause), .ce_pix(fz_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom2_a(fz_r2a), .rom2_d(rom2_d), .rom6_a(fz_r6a), .rom6_d(rom6_d),
    .rom2b_a(fz_r2b_a), .rom2b_d(rom2b_d), .rom4_a(fz_r4a), .rom4_d(rom4_d),
    .mcu_rom_a(fz_mcu_a), .mcu_rom_d(jf_mcu_d),
    .drom_en(fz_drom_en), .drom_a(fz_drom_a), .drom_q(ddr_q), .drom_rdy(ddr_rdy),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(fz_r), .video_g(fz_g), .video_b(fz_b), .video_hs(fz_hs), .video_vs(fz_vs), .video_hblank(fz_hb), .video_vblank(fz_vb),
    .m6809_0_i(fz_m6809_0_i), .m6809_0_o(m6809_0_o), .mcs48_i(fz_mcs48_0_i), .mcs48_o(mcs48_0_o),
    .sn76489_i(fz_sn76489_i), .sn76489_o(sn76489_o[0]),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(fz_hs_d), .hs_write(hs_write & is_fz),
    .pr_i(fz_pr_i), .pr_o(pool_o),
    .prom_rg_a(fz_prom_rg_a), .prom_rg_q(t8_prom_r_q), .prom_bl_a(fz_prom_bl_a), .prom_bl_q(t8_prom_g_q),
    .prom_clut_a(fz_prom_clut_a), .prom_clut_q(t8_prom_clut_q), .prom_slut_a(fz_prom_slut_a), .prom_slut_q(t8_prom_slut_q),
    .audio(fz_audio)
);

/////////////////////////////  Boards: Jungler / Tactician / Loco-Motion (sound: Time Pilot sound board, Loco-Motion map)  /////////////////////////////

jungler_board jungler
(
    .clk(clk), .reset(reset | ~is_jg), .pause(pause), .game(jg_game), .ce_pix(jg_ce),
    .in0(in0), .in1(in1), .in2(in2), .dsw0(dsw0), .dsw1(dsw1), .dsw2(coin),
    .rom0_a(jg_r0a), .rom0_d(rom0_d), .rom1_a(jg_r1a), .rom1_d(rom1_d), .rom1b_a(jg_r1b_a), .rom1b_d(rom1b_d),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(jg_r), .video_g(jg_g), .video_b(jg_b), .video_hs(jg_hs), .video_vs(jg_vs), .video_hblank(jg_hb), .video_vblank(jg_vb),
    .wd_reset(jg_wdr), .snd_latch(jg_latch), .snd_irq(jg_irq), .snd_mute(jg_mute),
    .z80_0_i(jg_z80_0_i), .z80_0_o(z80_0_o),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(jg_hs_d), .hs_write(hs_write & is_jg),
    .pr_i(jg_pr_i), .pr_o(pool_o),
    .prom_pal_a(jg_prom_pal_a), .prom_pal_q(cc_prom_pal_q),
    .prom_lut_a(jg_prom_lut_a), .prom_lut_q(cc_prom_clut_q),        // colour lookup PROM at 24020
    .prom_dot_a(jg_prom_dot_a), .prom_dot_q(cc_prom_slut_q)         // bullet dots PROM at 24120
);

// DDR3 ROM (ddr_rom byte port, top level): the running board's main CPU program window, index 0 0x40000-0x4FFFF
assign ddr_en = is_hs ? hs_drom_en : is_gb ? gb_drom_en : is_jb ? jb_drom_en : is_fz ? fz_drom_en : 1'b0;
assign ddr_a  = {9'h004, is_hs ? hs_drom_a : is_gb ? gb_drom_a : is_jb ? jb_drom_a : fz_drom_a};

logic signed [15:0] qa_audio;
assign qa_audio = is_hs ? hs_audio : is_jb ? jb_audio : is_fz ? fz_audio : is_tf ? tf_audio : is_sb ? sb_audio : is_ye ? ye_audio :
                  is_mk ? mk_audio : is_sl ? sl_audio : is_mz ? mz_audio : is_pd ? pd_audio : pg_audio;

assign audio_l = is_qa ? qa_audio : is_gb ? gb_audio : is_t8 ? t8_audio : is_cc ? cc_audio : is_gy ? gy_audio_l : is_jf ? jf_audio : tp_audio;
assign audio_r = is_qa ? qa_audio : is_gb ? gb_audio : is_t8 ? t8_audio : is_cc ? cc_audio : is_gy ? gy_audio_r : is_jf ? jf_audio : tp_audio;

endmodule
