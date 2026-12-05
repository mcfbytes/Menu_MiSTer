// de25_vbuf_probe.sv -- part of the DE25 framework. SPDX-License-Identifier: GPL-3.0-or-later
// Bench instrument: the scaler's (vbuf) read timing on clk_ddr, for the scan-out block's words 11-13.
// One read burst at a time is assumed (ascal issues one); a second accept restarts the measurement.
//  lat:   cycles from the read's accept to its first data word
//  burst: cycles from the read's accept to its last data word
//  gap:   cycles from a burst's last word to the next accept (the scaler's own wait), below 4096 only
// Outputs hold max, min and a 256-burst average; a clr level change on clk_lw clears them.

`default_nettype none

module de25_vbuf_probe
(
	input  wire        clk,
	input  wire        rst,
	input  wire        read,
	input  wire        waitrequest,
	input  wire  [7:0] burstcount,
	input  wire        readdatavalid,
	input  wire        clr_tgl,          // another clock's toggle: each change clears the statistics

	output reg  [31:0] w_max  = 32'd0,   // {burst_max, lat_max}
	output reg  [31:0] w_min  = 32'hFFFF_FFFF, // {burst_min, lat_min}
	output reg  [31:0] w_avg  = 32'd0    // {gap_max, lat_avg (last 256 bursts)}
);

reg  [2:0] clr_s = 3'd0;
always @(posedge clk) clr_s <= {clr_s[1:0], clr_tgl};
wire clr = clr_s[2] ^ clr_s[1];

reg        busy = 1'b0, first = 1'b0, gap_on = 1'b0;
reg [15:0] cnt = 16'd0, lat = 16'd0, gap = 16'd0;
reg  [7:0] left = 8'd0;
reg [23:0] lsum = 24'd0;
reg  [7:0] nsum = 8'd0;

wire acc = read & ~waitrequest;

always @(posedge clk) begin
	if (rst || clr) begin
		busy <= 0; first <= 0; gap_on <= 0; cnt <= 0; lat <= 0; gap <= 0; left <= 0; lsum <= 0; nsum <= 0;
		w_max <= 32'd0; w_min <= 32'hFFFF_FFFF; w_avg <= 32'd0;
	end
	else begin
		if (cnt != 16'hFFFF) cnt <= cnt + 1'd1;
		if (gap_on && gap != 16'hFFFF) gap <= gap + 1'd1;
		if (acc) begin
			busy <= 1; first <= 1; cnt <= 16'd1; left <= burstcount;
			if (gap_on && gap < 16'd4096 && gap > w_avg[31:16]) w_avg[31:16] <= gap;
			gap_on <= 0;
		end
		else if (busy && readdatavalid) begin
			if (first) begin
				first <= 0;
				lat   <= cnt;
				if (cnt > w_max[15:0]) w_max[15:0] <= cnt;
				if (cnt < w_min[15:0]) w_min[15:0] <= cnt;
			end
			left <= left - 1'd1;
			if (left == 8'd1) begin
				busy <= 0; gap_on <= 1; gap <= 16'd0;
				if (cnt > w_max[31:16]) w_max[31:16] <= cnt;
				if (cnt < w_min[31:16]) w_min[31:16] <= cnt;
				lsum <= lsum + (first ? cnt : lat);
				nsum <= nsum + 1'd1;
				if (nsum == 8'd255) begin
					w_avg[15:0] <= (lsum + (first ? cnt : lat)) >> 8;
					lsum <= 0;
				end
			end
		end
	end
end

endmodule

`default_nettype wire
