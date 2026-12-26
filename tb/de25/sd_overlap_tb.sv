// SPDX-License-Identifier: GPL-3.0-or-later
// tb/de25/shared.sh arm O: sys/sd_card.sv when a command comes while the host still answers the last one's request (CMD18, CMD12).
// +bt=NS a link word, +poll=US, half before the ack, +n=rounds, +seed, +wr=1 writes too, +rst=1 resets around a host's answer
`timescale 1ns/1ps
module sd_overlap_tb;
parameter WIDE = 0;
localparam AW = WIDE ? 7 : 8, DW = WIDE ? 15 : 7;
integer bt = 2800, poll = 40, n = 60, seed = 1, wrs = 0, rst = 0;
reg clk = 0; always #6 clk = ~clk;

reg         reset = 1, mounted = 0, ack = 0, bwr = 0, ss = 1, sck = 0, mosi = 1;
wire [31:0] lba;
wire        rd, wr, miso;
reg  [AW:0] ba = 0;
reg  [DW:0] bd = 0;
wire [DW:0] bq;
sd_card #(.WIDE(WIDE)) dut(.clk_sys(clk), .reset(reset), .sdhc(1'b1), .img_mounted(mounted), .img_size(64'd523837952),
	.sd_lba(lba), .sd_rd(rd), .sd_wr(wr), .sd_ack(ack), .sd_buff_addr(ba), .sd_buff_dout(bd), .sd_buff_din(bq),
	.sd_buff_wr(bwr), .clk_spi(clk), .ss(ss), .sck(sck), .mosi(mosi), .miso(miso));

integer errs = 0, moved = 0, late = 0, served = 0, written = 0, cmds = 0, cuts = 0;
task say(input [8*60-1:0] m, input integer a, input integer b); begin
	errs = errs + 1;
	if (errs <= 4) $display("FAIL %0s: %h, want %h (%0d us)", m, a, b, $time / 1000);
end endtask
// a sector's contents: its number and a version, which a write raises
reg  [7:0] ver [0:1023];
function [7:0] disk(input integer l, input integer i, input [7:0] v); disk = (i * 7) ^ (i >> 8) ^ (l * 29) ^ (l >> 3) ^ (v * 83); endfunction

// the host: reads the request, answers it after its poll, one word each BT; it may not see the number move before the end
integer i, l; reg w, busy = 0, okw; reg [15:0] v;
always begin
	@(negedge clk);
	if (rd | wr) begin
		busy = 1; w = wr; l = lba; okw = 1;
		#(poll * 1000 / 2); @(negedge clk);
		ack = 1;
		for (i = 0; i < 512; i = i + (WIDE ? 2 : 1)) begin
			ba = WIDE ? i / 2 : i;
			bd = WIDE ? {disk(l, i + 1, ver[l & 1023]), disk(l, i, ver[l & 1023])} : disk(l, i, ver[l & 1023]);
			bwr = ~w; @(negedge clk); bwr = 0;
			#(bt - 24); @(negedge clk);
			if (w) begin
				v = bq;
				if (v[7:0] !== disk(l, i, ver[l & 1023] + 8'd1)) okw = 0;
				if (WIDE && v[15:8] !== disk(l, i + 1, ver[l & 1023] + 8'd1)) okw = 0;
			end
			if (lba !== l && !reset) moved = moved + 1;
		end
		if (w) begin written = written + 1; ver[l & 1023] = ver[l & 1023] + 8'd1; if (!okw) say("a sector written with other data, number", l, l); end
		@(negedge clk); ack = 0; served = served + 1;
		#(poll * 1000 / 2); busy = 0;
	end
end

// the SPI master: sck is clk/6, 14 MHz, as the core's DMA drives it
reg [7:0] in; integer k;
task spi(input [7:0] o); begin
	for (k = 7; k >= 0; k = k - 1) begin mosi = o[k]; repeat (3) @(negedge clk); in[k] = miso; sck = 1; repeat (3) @(negedge clk); sck = 0; end
end endtask
integer q;
task cmd(input [5:0] c, input [31:0] a, input [7:0] r1); begin
	cmds = cmds + 1; if (busy) late = late + 1;
	spi(8'hFF); spi({2'b01, c}); spi(a[31:24]); spi(a[23:16]); spi(a[15:8]); spi(a[7:0]); spi(8'h95);
	q = 0; spi(8'hFF); while (in === 8'hFF && q < 16) begin spi(8'hFF); q = q + 1; end
	if (in !== r1) say("a command's answer", {c, in}, {c, r1});
end endtask
integer bad;
task get(input integer lb, input integer len); begin
	q = 0; spi(8'hFF); while (in === 8'hFF && q < 40000) begin spi(8'hFF); q = q + 1; end
	if (in !== 8'hFE) say("no data token, sector", in, lb);
	else begin
		bad = 0;
		for (q = 0; q < len; q = q + 1) begin spi(8'hFF); if (in !== disk(lb, q, ver[lb & 1023])) bad = bad + 1; end
		if (bad != 0) say("wrong bytes in a sector, number", bad, lb);
	end
end endtask
task put(input [7:0] token, input integer lb); reg [7:0] nv; begin
	nv = ver[lb & 1023] + 8'd1;
	spi(8'hFF); spi(token);
	for (q = 0; q < 512; q = q + 1) spi(disk(lb, q, nv));
	spi(8'h12); spi(8'h34); spi(8'hFF);
	if (in !== 8'hE5) say("the write's answer", in, 8'hE5);
	q = 0; spi(8'hFF); while (in !== 8'hFF && q < 40000) begin spi(8'hFF); q = q + 1; end
	if (in !== 8'hFF) say("busy for ever", in, 8'hFF);
	if (ver[lb & 1023] !== nv) say("ready before the sector is written, sector", lb, lb);
end endtask
task start; begin ss = 1; spi(8'hFF); ss = 0; cmd(0, 0, 8'h01); cmd(8, 32'h1AA, 8'h01); repeat (4) spi(8'hFF); cmd(55, 0, 8'h01); cmd(41, 32'h40000000, 8'h00); end endtask

integer t, s, m, r;
initial begin
	if ($value$plusargs("bt=%d", bt)); if ($value$plusargs("poll=%d", poll)); if ($value$plusargs("n=%d", n));
	if ($value$plusargs("seed=%d", seed)); if ($value$plusargs("wr=%d", wrs)); if ($value$plusargs("rst=%d", rst));
	for (t = 0; t < 1024; t = t + 1) ver[t] = 0;
	repeat (20) @(negedge clk); reset = 0; mounted = 1; repeat (4) @(negedge clk); mounted = 0;
	start;
	s = 2048;
	for (t = 0; t < n; t = t + 1) begin
		r = $random(seed); s = r[4] ? s + 1 : 2048 + r[14:6];
		case (wrs ? r[3:0] : 4'd0)
			1: begin cmd(24, s, 0); put(8'hFE, s); end
			2: begin cmd(25, s, 0); for (m = 0; m < 3; m = m + 1) put(8'hFC, s + m); spi(8'hFD); spi(8'hFF); spi(8'hFF); end
			3: begin cmd(17, s, 0); get(s, 512); spi(8'hFF); spi(8'hFF); end
			default: begin
				cmd(18, s, 0);
				for (m = 0; m <= (r[17:16] == 3 ? r[19:18] : 0); m = m + 1) begin if (m != 0) begin spi(8'hFF); spi(8'hFF); end get(s + m, 512); end
				if (r[20]) begin spi(8'hFF); spi(8'hFF); end
				cmd(12, 0, 0);
				if (r[21]) repeat (r[27:22]) spi(8'hFF);        // Wild Commander's pause: 130 us
			end
		endcase
		ss = 1; spi(8'hFF); ss = 0;
		if (rst && r[28]) begin                           // a reset before, in or after the answer; then a command, at once or not
			s = 2560 + r[14:6];
			cmd(r[29] ? 24 : 18, s, 0);
			if (r[29]) begin spi(8'hFF); spi(8'hFE); for (q = 0; q < 514; q = q + 1) spi(q < 512 ? disk(s, q, ver[s & 1023] + 8'd1) : 8'hFF); end
			#($urandom_range(poll * 700 + bt * (WIDE ? 256 : 512))) @(negedge clk);
			ss = 1; sck = 0; reset = 1; repeat (50) @(negedge clk); reset = 0; repeat (4) @(negedge clk); cuts = cuts + 1;
			if (r[30]) start; else begin spi(8'hFF); ss = 0; end
		end
	end
	$display("sd_overlap_tb: WIDE %0d word %0d ns poll %0d us: %0d commands, %0d while the host was busy, %0d sectors served, %0d written, sd_lba moved %0d, %0d resets, %0d errors",
		WIDE, bt, poll, cmds, late, served, written, moved, cuts, errs);
	if (moved != 0) $display("FAIL sd_lba moved between a request and the end of its answer");
	if (errs == 0 && moved == 0) $display("PASS sd_overlap_tb"); else $display("FAIL sd_overlap_tb: %0d errors", errs);
	$finish;
end
initial begin #2_000_000_000 $display("FAIL time out"); $finish; end
endmodule
