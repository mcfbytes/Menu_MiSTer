//============================================================================
//  mister_doorbell.v  --  Wave-P pilot doorbell block (G-F1)
//
//  One doorbell line (f2h_irq[8] = GIC SPI 48 = uio0 / mister_doorbell1
//  under the revised G-D1 DTS), one cause register, class BLK, on the LW
//  register bus out of hps_lw_bridge.  Everything (cause word, level
//  driver, clearing read, timestamp) lives in ONE clock domain (clk_100m)
//  so spec "deassert within one LW read round-trip" holds by construction.
//
//  Register map -- byte offsets inside the 2 MB LW window (0xFF200000).
//  The block claims 0x1000..0x101F; the matching CONF_STR declaration for
//  a future host is "IRQ:BLK=8:1000" (spec-draft s4.1).  EVERY other
//  offset of the window answers 0xDEADBEEF (H-1: decoded-but-unused is
//  safe, unanswered is a hang; the task pins the default data value).
//
//   0x1000  CAUSE   R : {12'h0, tag[3:0], payload[15:0]}  zero iff idle.
//                       tag is one-hot BLK ([16]) gated by pending --
//                       NEVER a hardwired 1 (spec s1 zero-iff-idle; a
//                       hardwired tag holds the line asserted forever).
//                       Read-to-clear, WHOLE WORD (BLK = value kind):
//                       commit happens on the accepted R beat, and a raise
//                       landing after the returned snapshot survives
//                       COMPLETE (generation compare) -- spec s1 no-loss.
//                   W : force-clear (pilot bring-up escape hatch; a raise
//                       in the same cycle still wins).
//   0x1004  RAISE   W : [15:0] payload, [31:16] delay N in clk cycles;
//                       schedules one raise N cycles after the write
//                       (N=0 -> next cycle).  G-F1(c).
//                   R : {armed, 15'h0, countdown[15:0]}.
//   0x1008  GEN     R : monotonic raise-generation counter (increments at
//                       each line assert; GO-2(b) free-running compare).
//   0x100C  TSTAMP  R : free-running cycle counter latched at last assert
//                       (10 ns granularity at 100 MHz).
//   0x1010  CYCLES  R : the free-running cycle counter, live (wraps ~43 s).
//   0x1014  FRAMES  R : {fcount[15:0], frame_div[15:0]}
//                   W : [15:0] frame_div -- raise every N frames (vsync),
//                       0 = off (DEFAULT).  [31:16] presets fcount.
//                       The pilot's hardware-periodic trigger: lets the
//                       ARM measure wake latency against vsync cadence
//                       with zero Main changes.
//   0x1018  CTRL    RW: [0] ACK_PACED  -- next raise only after the
//                       previous clearing read (GO-2(a): raises == drains
//                       by construction; deferred raises are held, not
//                       dropped, one deep per source),
//                       [1] STORM_WEDGE -- wedge the line high (GO-4;
//                       deliberate conformance violation for storm tests),
//                       [2] STORM_AUTO  -- auto-raise every STORM_DIV
//                       cycles (default 100000 = 1 kHz at 100 MHz).
//   0x101C  ID      R : 32'h4D444231 "MDB1" (provenance readback, B3).
//
//  Reset: clears cause/pending/raise/control state ONLY -- the line is low
//  and CAUSE reads 0 from configuration through reset release (spec s5.1,
//  s5.4).  The bus response path itself lives in hps_lw_bridge and is
//  reset-independent; reads here complete during reset by construction
//  (combinational decode, never stalls).
//
//  vsync is asynchronous (hdmi_tx_clk domain).  The sys_top.sdc exclusive
//  clock groups cut this path, so TimeQuest neither reports nor protects
//  it: the 2-FF synchronizer below is the required manual CDC (single
//  bit only -- nothing multi-bit crosses in).
//============================================================================

module mister_doorbell #(parameter STORM_DIV = 32'd100000)
(
	input             clk,        // clk_100m == h2f_user0_clk
	input             reset,      // clears doorbell state only, never the bus

	// LW register bus (from hps_lw_bridge)
	input      [20:0] lw_raddr,
	input             lw_ren,     // fetch: NO side effects
	input             lw_rd_ack,  // accepted R beat: read-to-clear commits
	output reg [31:0] lw_rdata,   // combinational, answers EVERY offset
	input      [20:0] lw_waddr,
	input             lw_write,   // accepted W beat
	input      [31:0] lw_wdata,
	input       [3:0] lw_be,

	input             vsync,      // async frame source (HDMI_TX_VS)
	output            doorbell    // level, LEVEL_HIGH -> f2h_irq[8]
);

localparam [15:0] BLOCK_SEL = 16'h0080;   // byte 0x1000 >> 5: claims 0x1000..0x101F

// register state
reg        pending       = 1'b0;
reg [15:0] payload       = 16'd0;
reg [31:0] gen           = 32'd0;
reg [31:0] snap_gen      = 32'd0;
reg [31:0] tstamp        = 32'd0;
reg [31:0] cycles        = 32'd0;   // free-running, never reset
reg        raise_armed   = 1'b0;
reg [15:0] raise_cnt     = 16'd0;
reg [15:0] raise_payload = 16'd0;
reg [15:0] fcount        = 16'd0;
reg [15:0] frame_div     = 16'd0;   // 0 = frame trigger off (default)
reg [15:0] frame_ctr     = 16'd0;
reg        ack_paced     = 1'b0;
reg        storm_wedge   = 1'b0;
reg        storm_auto    = 1'b0;
reg [31:0] storm_ctr     = 32'd0;
reg        man_deferred  = 1'b0;
reg        frm_deferred  = 1'b0;
reg        stm_deferred  = 1'b0;

// vsync CDC (2-FF) + edge detect; free-running, never reset
reg vs0 = 1'b0, vs1 = 1'b0, vs2 = 1'b0;
wire frame_tick = vs1 & ~vs2;

// decode
wire        rsel = (lw_raddr[20:5] == BLOCK_SEL);
wire        wsel = (lw_waddr[20:5] == BLOCK_SEL);
wire        rd_cause_fetch = lw_ren    & rsel & (lw_raddr[4:2] == 3'd0);
wire        rd_cause_ack   = lw_rd_ack & rsel & (lw_raddr[4:2] == 3'd0);
wire        wr_cause  = lw_write & wsel & (lw_waddr[4:2] == 3'd0);
wire        wr_raise  = lw_write & wsel & (lw_waddr[4:2] == 3'd1);
wire        wr_frames = lw_write & wsel & (lw_waddr[4:2] == 3'd5);
wire        wr_ctrl   = lw_write & wsel & (lw_waddr[4:2] == 3'd6);

// cause word: ZERO IFF IDLE.  Tag is combinational, gated by pending.
wire [31:0] cause_word = pending ? {12'd0, 4'b0001, payload} : 32'd0;

// raise sources
wire manual_hit = raise_armed & (raise_cnt == 16'd0);
wire frame_hit  = frame_tick & (frame_div != 16'd0)
                  & ({1'b0, frame_ctr} + 17'd1 >= {1'b0, frame_div});
wire storm_hit  = storm_auto & (storm_ctr == 32'd0);

// GO-2(a): with ACK_PACED set, the next raise waits until the previous
// clearing read has been observed (pending low again).
wire blocked     = ack_paced & pending;
wire want_manual = manual_hit | man_deferred;
wire want_frame  = frame_hit  | frm_deferred;
wire want_storm  = storm_hit  | stm_deferred;
wire fire        = ~blocked & (want_manual | want_frame | want_storm);

// read mux: combinational, total -- every offset of the 2MB answers
always @(*) begin
	if (rsel) begin
		case (lw_raddr[4:2])
			3'd0: lw_rdata = cause_word;
			3'd1: lw_rdata = {raise_armed, 15'd0, raise_cnt};
			3'd2: lw_rdata = gen;
			3'd3: lw_rdata = tstamp;
			3'd4: lw_rdata = cycles;
			3'd5: lw_rdata = {fcount, frame_div};
			3'd6: lw_rdata = {29'd0, storm_auto, storm_wedge, ack_paced};
			3'd7: lw_rdata = 32'h4D444231;              // "MDB1"
		endcase
	end
	else lw_rdata = 32'hDEADBEEF;                       // H-1 default data
end

always @(posedge clk) begin
	// free-running observables and the CDC chain: never reset
	cycles <= cycles + 32'd1;
	vs0    <= vsync;
	vs1    <= vs0;
	vs2    <= vs1;

	if (reset) begin
		pending      <= 1'b0;
		payload      <= 16'd0;
		gen          <= 32'd0;
		snap_gen     <= 32'd0;
		tstamp       <= 32'd0;
		raise_armed  <= 1'b0;
		raise_cnt    <= 16'd0;
		raise_payload<= 16'd0;
		fcount       <= 16'd0;
		frame_div    <= 16'd0;
		frame_ctr    <= 16'd0;
		ack_paced    <= 1'b0;
		storm_wedge  <= 1'b0;
		storm_auto   <= 1'b0;
		storm_ctr    <= 32'd0;
		man_deferred <= 1'b0;
		frm_deferred <= 1'b0;
		stm_deferred <= 1'b0;
	end
	else begin
		// ---- timers / counters -------------------------------------
		if (raise_armed && raise_cnt != 16'd0) raise_cnt <= raise_cnt - 16'd1;

		if (frame_tick) begin
			fcount <= fcount + 16'd1;
			if (frame_div == 16'd0) frame_ctr <= 16'd0;
			else if (frame_hit)     frame_ctr <= 16'd0;
			else                    frame_ctr <= frame_ctr + 16'd1;
		end

		if (storm_auto) storm_ctr <= (storm_ctr == 32'd0) ? (STORM_DIV - 32'd1)
		                                                  : (storm_ctr - 32'd1);
		else            storm_ctr <= 32'd0;

		// ---- deferral bookkeeping (held, not dropped; one deep) ----
		if (blocked) begin
			if (manual_hit) man_deferred <= 1'b1;
			if (frame_hit)  frm_deferred <= 1'b1;
			if (storm_hit)  stm_deferred <= 1'b1;
		end

		// ---- clearing side: accepted R beat only (never ARVALID) ---
		// snapshot generation at fetch; commit the whole-word clear at
		// the accepted beat only if no raise landed since the snapshot
		// (spec s1 no-loss: the newer complete value survives, never a
		// merge/residue).
		if (rd_cause_fetch) snap_gen <= gen;
		if (rd_cause_ack && (gen == snap_gen)) begin
			pending <= 1'b0;
			payload <= 16'd0;
		end
		if (wr_cause) begin                    // pilot force-clear
			pending <= 1'b0;
			payload <= 16'd0;
		end

		// ---- raise: LAST, so a same-cycle raise beats any clear ----
		if (fire) begin
			pending <= 1'b1;
			payload <= want_manual ? raise_payload :
			           want_frame  ? fcount       : gen[15:0];
			gen     <= gen + 32'd1;
			tstamp  <= cycles;
			if (want_manual) begin raise_armed <= 1'b0; man_deferred <= 1'b0; end
			if (want_frame)  frm_deferred <= 1'b0;
			if (want_storm)  stm_deferred <= 1'b0;
		end

		// ---- register writes: accepted W beat, byte-enable gated ---
		// (after the fire block: a re-arm written in the fire cycle wins)
		if (wr_raise) begin
			if (lw_be[0]) raise_payload[7:0]  <= lw_wdata[7:0];
			if (lw_be[1]) raise_payload[15:8] <= lw_wdata[15:8];
			if (lw_be[2]) raise_cnt[7:0]      <= lw_wdata[23:16];
			if (lw_be[3]) raise_cnt[15:8]     <= lw_wdata[31:24];
			raise_armed <= 1'b1;
		end
		if (wr_frames) begin
			if (lw_be[0]) frame_div[7:0]  <= lw_wdata[7:0];
			if (lw_be[1]) frame_div[15:8] <= lw_wdata[15:8];
			if (lw_be[2]) fcount[7:0]     <= lw_wdata[23:16];
			if (lw_be[3]) fcount[15:8]    <= lw_wdata[31:24];
			frame_ctr <= 16'd0;
		end
		if (wr_ctrl && lw_be[0]) begin
			ack_paced   <= lw_wdata[0];
			storm_wedge <= lw_wdata[1];
			storm_auto  <= lw_wdata[2];
		end
	end
end

// LEVEL_HIGH: assert while cause != 0 (plus the deliberate GO-4 wedge).
// Low at reset and from configuration (all state initialized to 0).
assign doorbell = pending | storm_wedge;

endmodule
