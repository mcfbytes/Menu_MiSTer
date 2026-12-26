// SPDX-License-Identifier: GPL-3.0-or-later
// menu_clear.sh's bench: menu.sv, the pll wrapper and de25/rtl/sdram_clear.sv on two strict SDRAM models that start full
// of non-zero words; the text before (emu_ref) beside it; then a cut at any time and rtl/sdram.sv as the next core.
`timescale 1ns/1ps

// An IS42VM16320G by clock edges, CL2 or CL3, bursts of one. READ data is on the bus for the clock its latency names.
module mc_chip #(parameter integer ID = 0, TRCD = 18, TRP = 18, TRAS = 42, TRC = 60, TRRD = 12, TRFC = 80, TWR = 15,
	TIS = 1500, TIH = 1000) (
	input  wire        clk, cke, ncs, nras, ncas, nwe, dqml, dqmh, quiet,
	input  wire [1:0]  ba,
	input  wire [12:0] a,
	input  wire [15:0] d,
	output reg         oe, output reg [15:0] q
);
bit [15:0] mem [0:(1<<25)-1];          // {row, bank, column}
bit        open [4];
bit [12:0] row [4];
realtime   t_act [4], t_pre [4], t_wr [4], t_ref = -1000, t_lmr = -1000, t_last = -1000, t_first = -1, t_lastwr = 0, t_pin = 0, t_clk = 0;
realtime   ring [8192];                // the last 8192 refreshes
realtime   worst = 0;
integer    errors = 0, n_ref = 0, n_wr = 0, n_rd = 0, n_act = 0, n_lmr = 0, ini = 0;
bit        strict = 1, pre = 0, moded = 0, q0_v = 0, q1_v = 0, seen = 0;
bit [15:0] q0, q1;
bit [24:0] w;

function automatic bit [15:0] fill(input bit [24:0] x);
	bit [15:0] v;
	v = 16'(32'(x) * 32'd40503 >> 5) ^ 16'(x >> 11) ^ 16'(ID * 16'h1357);
	return v == 0 ? 16'hFFFF : v;
endfunction
function automatic void err(input string s);
	if (quiet) return;
	errors++;
	if (errors <= 6) $display("CHIP %0d: %s at %0.1f ns", ID, s, $realtime);
endfunction
// a new core: its start-up is checked again; the chip has had its power-up wait and refreshes already
function automatic void epoch();
	moded = 0; pre = 0; strict = 0; seen = 0; n_ref = 0; endfunction

initial begin
	oe = 0; q = 0;
	for (int i = 0; i < 4; i++) begin t_act[i] = -1000; t_pre[i] = -1000; t_wr[i] = -1000; end
	for (int i = 0; i < (1<<25); i++) mem[i] = fill(25'(i));
end
always @(ncs, nras, ncas, nwe, ba, a, d, dqml, dqmh, cke) begin
	t_pin = $realtime;
	if (seen && $realtime - t_clk < TIH / 1000.0) err("hold");
end
always @(posedge clk) begin
	realtime t;
	t = $realtime;
	if (t_first < 0) t_first = t;
	oe <= #1 q1_v; q <= #1 q1; q1_v = q0_v; q1 = q0; q0_v = 0;
	if (seen && t - t_pin < TIS / 1000.0) err("setup");
	seen = 1; t_clk = t;
	if (cke && !ncs) case ({nras, ncas, nwe})
		3'b011: begin
			n_act++;
			if (open[ba]) err("ACTIVE to an open bank");
			if (!moded) err("ACTIVE before the mode");
			if (t - t_pre[ba] < TRP) err("tRP");
			if (t - t_act[ba] < TRC) err("tRC");
			if (t - t_last < TRRD) err("tRRD");
			if (t - t_ref < TRFC) err("tRFC to ACTIVE");
			if (t - t_lmr < 19) err("tMRD");
			open[ba] = 1; row[ba] = a; t_act[ba] = t; t_last = t;
		end
		3'b101, 3'b100: begin
			if (!open[ba]) err("READ or WRITE to a closed bank");
			if (t - t_act[ba] < TRCD) err("tRCD");
			w = {row[ba], ba, a[9:0]};
			if (nwe) begin if (!quiet) n_rd++; q0_v = 1; q0 = mem[w]; end
			else begin
				if (oe || q1_v || q0_v) err("WRITE into a read's data");
				if (!dqmh) mem[w][15:8] = d[15:8];
				if (!dqml) mem[w][7:0]  = d[7:0];
				n_wr++; t_wr[ba] = t; t_lastwr = t;
			end
			// auto precharge: closed as soon as tRAS and tWR allow
			if (a[10]) begin
				open[ba] = 0; t_pre[ba] = t + (nwe ? 20 : TWR);
				if (t_pre[ba] - t_act[ba] < TRAS) t_pre[ba] = t_act[ba] + TRAS;
			end
		end
		3'b010: begin
			if (strict && t - t_first < 200000) err("PRECHARGE inside the power-up wait");
			for (int i = 0; i < 4; i++) if (a[10] || ba == i) begin
				if (open[i] && t - t_act[i] < TRAS) err("tRAS");
				if (open[i] && t - t_wr[i] < TWR) err("tWR");
				if (moded && open[i] && t - t_act[i] > 100000) err("tRAS maximum");
				open[i] = 0; t_pre[i] = t;
			end
			pre |= a[10];
		end
		3'b001: begin
			for (int i = 0; i < 4; i++) begin
				if (open[i]) err("REFRESH with a bank open");
				if (t - t_pre[i] < TRP) err("tRP to REFRESH");
			end
			if (!pre) err("REFRESH before PRECHARGE ALL");
			if (t - t_ref < TRFC) err("tRFC");
			if (!moded) ini++;
			else begin
				if (n_ref >= 8192 && t - ring[n_ref & 8191] > worst) worst = t - ring[n_ref & 8191];
				ring[n_ref & 8191] = t; n_ref++;
			end
			t_ref = t;
		end
		3'b000: begin
			n_lmr++;
			if (!pre) err("LOAD MODE before PRECHARGE ALL");
			for (int i = 0; i < 4; i++) begin if (open[i]) err("LOAD MODE with a bank open"); if (t - t_pre[i] < TRP) err("tRP to LOAD MODE"); end
			if (strict && ini < 8) err("LOAD MODE without 8 refreshes");
			if (t - t_ref < TRFC) err("tRFC to LOAD MODE");
			if (ba != 0) err("LOAD MODE with BA not 0");
			if (a != 13'b000_1_00_010_0_000) err("LOAD MODE is not CL2, bursts of one, single writes");
			moded = 1; t_lmr = t;
		end
		default: ;
	endcase
end
endmodule

// ---- what the menu needs around it ----
module de25_pll_core(input wire refclk, rst, output reg outclk_0, output reg outclk_1, output wire locked);
integer n = 0;
assign locked = n > 20000 / 10;
initial begin outclk_0 = 0; outclk_1 = 0; end
always #5 if (!rst || n != 0) begin
	n = n + 1; outclk_0 = ~outclk_0;
	if (n > 1) outclk_1 = ~outclk_0;
end
endmodule
module hps_io #(parameter CONF_STR = 0) (input wire clk_sys, inout wire [383:0] HPS_BUS, output wire forced_scandoubler,
	output wire [31:0] status, input wire [15:0] status_menumask);
assign status = {23'd0, 3'b101, menu_clear_tb.fb, 5'd0}, forced_scandoubler = 0;
endmodule
module lfsr #(parameter N = 63) (output wire [N:0] rnd);
assign rnd = menu_clear_tb.noise[N:0];
endmodule
module altddio_out #(parameter extend_oe_disable = "", intended_device_family = "", invert_output = "", lpm_hint = "", lpm_type = "",
	oe_reg = "", power_up_high = "", width = 1) (input wire datain_h, datain_l, outclock, aclr, aset, oe, outclocken, sclr, sset,
	output wire dataout);
assign dataout = outclock ? datain_h : datain_l;
endmodule

module menu_clear_tb;
real    cut_ms = 0, t_ms = 780;
bit     fb = 0;
bit [63:0] noise = 64'h123456789abcdef1;
bit     CLK_50M = 0, CLK_AUDIO = 0, RESET = 1;
always #10 CLK_50M = ~CLK_50M;
always #20.345 CLK_AUDIO = ~CLK_AUDIO;
always @(posedge CLK_50M) noise <= {noise[62:0], noise[63] ^ noise[62] ^ noise[60] ^ noise[59]};

// ---- the menu, and the text before it, on the same inputs ----
wire [383:0] HPS_BUS, ref_hps;
wire PLL_REFCLK = CLK_50M, PLL_REFRST = 0;
wire [11:0] HDMI_WIDTH = 1920, HDMI_HEIGHT = 1080, LFB_WIDTH = 640, LFB_HEIGHT = 240;
wire [5:0]  LFB_FMT = 6'b000110;
wire [31:0] LFB_BASE = 32'h2200_0000;
wire [13:0] LFB_STRIDE = 2560;
wire SD_MISO = 1, SD_CD = 1, UART_CTS = 0, UART_RXD = noise[3], UART_DSR = 0, OSD_STATUS = 0;
wire [6:0] USER_IN = noise[40:34];
reg         DDRAM_BUSY = 0, DDRAM_DOUT_READY = 0;
reg  [63:0] DDRAM_DOUT = 0;
wire [15:0] dq_m, dq_c, dq_x;
wire [12:0] a_m;  wire [1:0] ba_m; wire ck_m, cke_m, ml_m, mh_m, cs_m, we_m, ras_m, cas_m;
`define PORTS(o, dq, ck, cke, a, ba, ml, mh, cs, we, ras, cas, hps) \
	.CLK_50M, .PLL_REFCLK, .PLL_REFRST, .RESET, .HPS_BUS(hps), .HDMI_WIDTH, .HDMI_HEIGHT, .LFB_FMT, .LFB_BASE, .LFB_WIDTH, \
	.LFB_HEIGHT, .LFB_STRIDE, .CLK_AUDIO, .SD_MISO, .SD_CD, .DDRAM_BUSY, .DDRAM_DOUT, .DDRAM_DOUT_READY, .UART_CTS, .UART_RXD, \
	.UART_DSR, .USER_IN, .OSD_STATUS, .CLK_VIDEO(), .ADC_BUS(), \
	.CE_PIXEL(o[0]), .VGA_HS(o[1]), .VGA_VS(o[2]), .VGA_DE(o[3]), .VGA_F1(o[4]), .VGA_SCALER(o[5]), .VGA_DISABLE(o[6]), .VGA_SL(o[8:7]), \
	.VGA_R(o[16:9]), .VGA_G(o[24:17]), .VGA_B(o[32:25]), .VIDEO_ARX(o[45:33]), .VIDEO_ARY(o[58:46]), .HDMI_FREEZE(o[59]), \
	.HDMI_BLACKOUT(o[60]), .HDMI_BOB_DEINT(o[61]), .LED_USER(o[62]), .LED_POWER(o[64:63]), .LED_DISK(o[66:65]), .BUTTONS(o[68:67]), \
	.AUDIO_L(o[84:69]), .AUDIO_R(o[100:85]), .AUDIO_S(o[101]), .AUDIO_MIX(o[103:102]), .DDRAM_BURSTCNT(o[111:104]), \
	.DDRAM_ADDR(o[140:112]), .DDRAM_RD(o[141]), .DDRAM_DIN(o[205:142]), .DDRAM_BE(o[213:206]), .DDRAM_WE(o[214]), \
	.UART_RTS(o[215]), .UART_TXD(o[216]), .UART_DTR(o[217]), .USER_OUT(o[224:218]), .SD_SCK(), .SD_MOSI(), .SD_CS(), \
	.SDRAM_DQ(dq), .SDRAM_CLK(ck), .SDRAM_CKE(cke), .SDRAM_A(a), .SDRAM_BA(ba), .SDRAM_DQML(ml), .SDRAM_DQMH(mh), .SDRAM_nCS(cs), \
	.SDRAM_nWE(we), .SDRAM_nRAS(ras), .SDRAM_nCAS(cas)
wire [224:0] o_n, o_r;
wire clk_n, clk_r;
emu     menu  (`PORTS(o_n, dq_m, ck_m, cke_m, a_m, ba_m, ml_m, mh_m, cs_m, we_m, ras_m, cas_m, HPS_BUS), .DDRAM_CLK(clk_n));
emu_ref prev(`PORTS(o_r, dq_x, , , , , , , , , , , ref_hps), .DDRAM_CLK(clk_r));
integer differ = 0, compared = 0, n_ddrw = 0, n_ddrr = 0;
always @(negedge clk_n) begin
	compared++;
	if (o_n !== o_r || menu.cfg !== prev.cfg) begin differ++; if (differ < 4) $display("FAIL: an output differs from the text before at %0.1f ns: %h", $realtime, o_n ^ o_r); end
end
// DDR with random waits, both sides asking the same thing
bit [7:0] beats = 0;
always @(posedge clk_n) begin
	DDRAM_BUSY <= noise[20:19] == 0; DDRAM_DOUT_READY <= 0;
	if (!DDRAM_BUSY && o_n[214]) n_ddrw++;
	if (!DDRAM_BUSY && o_n[141]) begin beats <= o_n[111:104]; n_ddrr++; end
	else if (beats != 0 && noise[25]) begin beats <= beats - 1'd1; DDRAM_DOUT_READY <= 1; DDRAM_DOUT <= noise; end
end

// ---- the next core: rtl/sdram.sv, the DE10's controller of many cores, at 100 MHz ----
bit         clk_c = 0, on = 0, sel = 0, rd = 0, wr = 0, glitch = 0;
bit  [26:0] ad = 0;
bit  [15:0] di = 0;
wire [15:0] dout;
wire        rdy;
wire [12:0] a_c;  wire [1:0] ba_c; wire ck_c, cke_c, ml_c, mh_c, cs_c, we_c, ras_c, cas_c;
always #5 if (on) clk_c = ~clk_c;
sdram core(.init(1'b0), .clk(clk_c), .SDRAM_DQ(dq_c), .SDRAM_A(a_c), .SDRAM_DQML(ml_c), .SDRAM_DQMH(mh_c), .SDRAM_BA(ba_c), .SDRAM_nCS(cs_c),
	.SDRAM_nWE(we_c), .SDRAM_nRAS(ras_c), .SDRAM_nCAS(cas_c), .SDRAM_CLK(ck_c), .SDRAM_CKE(cke_c), .wtbt(2'd3), .addr(ad), .dout(dout), .din(di),
	.we(wr), .rd(rd), .ready(rdy));

// ---- the board: the pins of the design that is loaded; while none is, pulled up, with one edge of anything ----
bit        g_ck = 1;
bit [24:0] g = '1;
wire ck, cke, ml, mh, cs, we, ras, cas;  wire [12:0] a;  wire [1:0] ba;
assign {ck, cke, ml, mh, cs, we, ras, cas, a, ba} = !glitch ? (sel ? {ck_c, cke_c, ml_c, mh_c, cs_c, we_c, ras_c, cas_c, a_c, ba_c} :
	{ck_m, cke_m, ml_m, mh_m, cs_m, we_m, ras_m, cas_m, a_m, ba_m}) : {g_ck, 1'b1, g[20:0]};
wire [15:0] d = glitch ? 16'hFFFF : sel ? dq_c : dq_m;
wire        oe0, oe1;  wire [15:0] q0, q1;
pullup pm[15:0](dq_m);  pullup pc[15:0](dq_c);  pullup px[15:0](dq_x);
assign dq_m = !sel && (oe0 || oe1) ? (oe0 ? q0 : q1) : 16'hzzzz;
assign dq_c =  sel && (oe0 || oe1) ? (oe0 ? q0 : q1) : 16'hzzzz;
mc_chip #(.ID(0)) c0(.clk(ck), .cke(cke), .ncs(cs),  .nras(ras), .ncas(cas), .nwe(we), .dqml(ml), .dqmh(mh), .quiet(glitch), .ba(ba), .a(a), .d(d), .oe(oe0), .q(q0));
mc_chip #(.ID(1)) c1(.clk(ck), .cke(cke), .ncs(~cs), .nras(ras), .ncas(cas), .nwe(we), .dqml(ml), .dqmh(mh), .quiet(glitch), .ba(ba), .a(a), .d(d), .oe(oe1), .q(q1));

integer bad = 0, left0 = 0, left1 = 0, other = 0, hole = 0, other1 = 0, hole1 = 0;
bit [15:0] v, x;
bit [24:0] w;
real t_done;
function automatic bit [24:0] place(input bit [26:0] b); return {b[13:1], b[24:23], b[25], b[22:14]}; endfunction   // rtl/sdram.sv's
task automatic go(input bit isw, input bit [26:0] b, input bit [15:0] val);
	@(posedge clk_c); ad = b; di = val; if (isw) wr = 1; else rd = 1;
	@(posedge clk_c); #1; wr = 0; rd = 0;
	repeat (3) @(posedge clk_c);
	while (!rdy) @(posedge clk_c);
endtask

initial begin
	void'($value$plusargs("cut=%f", cut_ms)); void'($value$plusargs("t=%f", t_ms));
	// the DDR clearing's first 64 MB (21 s) write nothing: start it just below
	#100 menu.addr = 29'h3FFFE00; prev.addr = 29'h3FFFE00;
	fork begin #3000 RESET = 0; #4000000 fb = 1; #20000000 fb = 0; end join_none
	#((cut_ms > 0 ? cut_ms : t_ms) * 1000000.0 + $urandom % 10);
	// ---- the cut: no clock from here; one edge with any command but a WRITE on the pins as they float
	t_done = c1.n_wr != 0 ? c1.t_lastwr : c0.t_lastwr;
	glitch = 1; g = 25'($urandom);
	if (g[17:15] == 3'b010) g[17:15] = 3'b111;   // {nWE, nRAS, nCAS} of a WRITE is 0 1 0
	g_ck = 0; #5 g_ck = 1; #5 g = '1;
	for (int i = 0; i < (1<<25); i++) begin
		w = 25'(i);
		if (c0.mem[i] != 0) begin left0++; if (c0.mem[i] != c0.fill(w)) other++; end
		else if (left0 != 0) hole++;
		if (c1.mem[i] != 0) begin left1++; if (c1.mem[i] != c1.fill(w)) other1++; end
		else if (left1 != 0) hole1++;
	end
	$display("menu: %0d WRITEs, the last %0.3f ms after the start; chip 0: %0d words not zero, %0d of them changed, %0d zeros after the first; chip 1: %0d not zero, %0d changed, %0d zeros after the first",
		c0.n_wr + c1.n_wr, t_done / 1e6, left0, other, hole, left1, other1, hole1);
	$display("menu: chip errors %0d and %0d; refreshes %0d and %0d, the longest 8192 in %0.2f and %0.2f ms; %0d clocks beside the text before, %0d differ; DDR %0d writes %0d reads",
		c0.errors, c1.errors, c0.n_ref, c1.n_ref, c0.worst / 1e6, c1.worst / 1e6, compared, differ, n_ddrw, n_ddrr);
	if (c0.errors + c1.errors + c0.n_rd + c1.n_rd + differ + other != 0) bad++;
	if (other1 != 0 || hole1 != 0) bad++;
	if (left0 != 0 && (left1 != 1<<25 || c1.n_wr != 0)) bad++;   // chip 0 whole before chip 1 begins
	if (c0.worst > 64e6 || (cut_ms == 0 && t_ms > 420 && c0.worst == 0)) bad++;
	if (cut_ms == 0 && left0 + left1 != 0) bad++;
	if (hole != 0) bad++;                  // the rows are cleared in order: a cut leaves one border
	// ---- the next core starts, writes and reads both chips
	#100000 c0.epoch(); c1.epoch(); sel = 1; #1 glitch = 0; on = 1;
	@(posedge clk_c); while (!rdy) @(posedge clk_c);
	for (int i = 0; i < 3000; i++) begin
		ad = 27'($urandom) & ~27'd1;
		w = place(ad);
		v = ad[26] ? c1.mem[w] : c0.mem[w];
		go(0, ad, 0); if (dout !== v) begin bad++; if (bad < 5) $display("FAIL read %h: %h, not %h", ad, dout, v); end
		x = 16'($urandom);
		go(1, ad, x); repeat (12) @(posedge clk_c);
		if ((ad[26] ? c1.mem[w] : c0.mem[w]) != x) begin bad++; if (bad < 5) $display("FAIL write %h", ad); end
	end
	$display("next core: %0d reads, chip errors %0d and %0d", c0.n_rd + c1.n_rd, c0.errors, c1.errors);
	if (c0.errors + c1.errors != 0 || c0.n_rd == 0 || c1.n_rd == 0) bad++;
	$display("%s menu_clear", bad == 0 ? "PASS" : "FAIL");
	$finish;
end
endmodule
