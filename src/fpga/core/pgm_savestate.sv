// SPDX-License-Identifier: GPL-3.0-or-later
// Pocket Memories (APF savestates) for the PGM core.
//
// The MiSTer savestate logic in PGM.sv (memory_stream / save_state_data)
// gathers the whole machine state into one blob and scatters it back. On
// MiSTer the blob lives in DDR at SS_DDR_BASE; here it lives in CRAM1, which
// the core does not otherwise use (pgm_pocket_ddr with PAGE 0x3E, so the
// MiSTer address 0x3E00_0000 is CRAM1 word 0). The blob is byte-for-byte a
// MiSTer .ss file: 64-bit little-endian words, header first.
//
// APF sees the blob at bridge address BASE (0x4000_0000):
//   Save (0x00A0 start): pause the PGM (ss_do_save), wait for the state
//     machine to finish writing CRAM1, read the header for the size, then
//     answer APF's reads from a 256-word ring that is filled ahead of APF
//     from CRAM1 (as pgm_nvram does for the work RAM). APF reads at its own
//     pace with no flow control; the ring holds 256 words of lead and CRAM1
//     refills it far faster than APF has read so far on this core.
//   Load: APF writes the blob before it sends 0x00A4. Writes land in a
//     256-word buffer (indexed by address; a write to word 0 starts a new
//     blob) that is copied to CRAM1 in 64-bit words as they arrive. On 0x00A4
//     the rest is copied and the PGM restores (ss_do_restore).
//
// Bridge data is big-endian: bridge word N holds blob bytes 4N..4N+3 in bits
// 31:24..7:0, so each 32-bit half of a CRAM1 word is byte-swapped.
module pgm_savestate #(
    parameter [31:0] BASE     = 32'h4000_0000,   // bridge window (4 MiB)
    parameter [31:0] MEM_BASE = 32'h3E00_0000,   // blob address on the ss memory
    parameter [31:0] MAX_SIZE = 32'h0040_0000
)(
    // APF bridge (clk_74a)
    input  wire        bridge_clk,
    input  wire        bridge_wr,
    input  wire        bridge_rd,
    input  wire [31:0] bridge_addr,
    input  wire [31:0] bridge_wr_data,
    output wire        bridge_hit,
    output reg  [31:0] bridge_rd_data = 0,

    // core_bridge_cmd savestate handshake (clk_74a)
    input  wire        savestate_start,
    output reg         savestate_start_ack = 0,
    output wire        savestate_start_busy,
    output wire        savestate_start_ok,
    output wire        savestate_start_err,
    input  wire        savestate_load,
    output reg         savestate_load_ack = 0,
    output wire        savestate_load_busy,
    output wire        savestate_load_ok,
    output wire        savestate_load_err,
    output reg  [31:0] savestate_size = 32'h000A_0B58,  // size of the last save

    // PGM side (clk_sys)
    input  wire        sys_clk,
    input  wire        sys_reset,
    input  wire        pgm_running,      // PGM out of reset (a game is running)
    output reg         ss_do_save = 0,
    output reg         ss_do_restore = 0,
    input  wire  [3:0] ss_state,         // PGM ss state machine, 0 = idle
    ddr_if.to_host     mem               // ss memory (CRAM1), shared with PGM via ddr_mux
);
    function automatic [31:0] bswap(input [31:0] w);
        bswap = {w[7:0], w[15:8], w[23:16], w[31:24]};
    endfunction
    function automatic [20:0] bin2gray(input [20:0] b);
        bin2gray = b ^ (b >> 1);
    endfunction
    function automatic [20:0] gray2bin(input [20:0] g);
        integer i;
        begin
            gray2bin[20] = g[20];
            for (i = 19; i >= 0; i = i - 1) gray2bin[i] = gray2bin[i+1] ^ g[i];
        end
    endfunction

    // ------------------------------------------------------------------
    // Bridge clock domain
    // ------------------------------------------------------------------
    assign bridge_hit = bridge_addr[31:22] == BASE[31:22];
    wire [19:0] word_index = bridge_addr[21:2];

    reg [31:0] ld_buf [0:255];     // load: bridge writes -> sys copies to CRAM1
    reg [31:0] sv_ring [0:255];    // save: sys fills from CRAM1 -> bridge reads
    reg [31:0] ring_q = 0;

    reg [20:0] wr_count_gray = 0;  // Gray code of (last written word + 1)
    reg        ld_start_toggle = 0;
    reg [20:0] read_gray = 0;      // Gray code of the last word APF read
    reg        cmd_toggle = 0;     // flips for each start/load command
    reg        cmd_is_load = 0;
    reg        start_prev = 0, load_prev = 0;

    // sys -> bridge
    reg        sv_epoch = 0;       // flips when a save starts: read position restarts
    (* async_reg = "true" *) reg [2:0] epoch_sync = 0;
    reg        epoch_seen = 0;
    reg        st_ack = 0, st_busy = 0, st_ok = 0, st_err = 0, st_is_load = 0;
    reg [31:0] st_size = 32'h000A_0B58;
    (* async_reg = "true" *) reg [4:0] st_meta = 0, st_sync = 0;
    (* async_reg = "true" *) reg [31:0] size_meta = 32'h000A_0B58;

    always @(posedge bridge_clk) begin
        ring_q <= sv_ring[word_index[7:0]];
        if (bridge_wr && bridge_hit) begin
            ld_buf[word_index[7:0]] <= bridge_wr_data;
            wr_count_gray <= bin2gray({1'b0, word_index} + 21'd1);
            if (word_index == 0) ld_start_toggle <= ~ld_start_toggle;
        end

        epoch_sync <= {epoch_sync[1:0], sv_epoch};
        if (epoch_sync[2] != epoch_seen) begin
            epoch_seen <= epoch_sync[2];
            read_gray <= 0;
        end else if (bridge_rd && bridge_hit) begin
            read_gray <= bin2gray({1'b0, word_index});
        end
        // bridge_rd pulses once the address is stable: latch its data, which
        // APF takes at its next read.
        if (bridge_rd && bridge_hit) bridge_rd_data <= ring_q;

        start_prev <= savestate_start;
        load_prev <= savestate_load;
        savestate_start_ack <= 0;
        savestate_load_ack <= 0;
        if (savestate_start && !start_prev) begin
            savestate_start_ack <= 1;
            cmd_is_load <= 0;
            cmd_toggle <= ~cmd_toggle;
        end else if (savestate_load && !load_prev) begin
            savestate_load_ack <= 1;
            cmd_is_load <= 1;
            cmd_toggle <= ~cmd_toggle;
        end

        st_meta <= {st_ack, st_busy, st_ok, st_err, st_is_load};
        st_sync <= st_meta;
        size_meta <= st_size;
        savestate_size <= size_meta;
    end

    // Until the sys side has taken the newest command, report it as busy.
    wire pending = cmd_toggle != st_sync[4];
    wire s_busy = st_sync[3], s_ok = st_sync[2], s_err = st_sync[1], s_load = st_sync[0];
    assign savestate_start_busy = pending ? !cmd_is_load : (!s_load && s_busy);
    assign savestate_start_ok   = !pending && !s_load && s_ok;
    assign savestate_start_err  = !pending && !s_load && s_err;
    assign savestate_load_busy  = pending ? cmd_is_load : (s_load && s_busy);
    assign savestate_load_ok    = !pending && s_load && s_ok;
    assign savestate_load_err   = !pending && s_load && s_err;

    // ------------------------------------------------------------------
    // System clock domain
    // ------------------------------------------------------------------
    (* async_reg = "true" *) reg [2:0] cmd_sync = 0, ld_start_sync = 0;
    (* async_reg = "true" *) reg [20:0] wr_gray_meta = 0, wr_gray_sync = 0;
    (* async_reg = "true" *) reg [20:0] rd_gray_meta = 0, rd_gray_sync = 0;
    (* async_reg = "true" *) reg cmd_load_meta = 0, cmd_load_sync = 0;
    always @(posedge sys_clk) begin
        cmd_sync <= {cmd_sync[1:0], cmd_toggle};
        ld_start_sync <= {ld_start_sync[1:0], ld_start_toggle};
        wr_gray_meta <= wr_count_gray;
        wr_gray_sync <= wr_gray_meta;
        rd_gray_meta <= read_gray;
        rd_gray_sync <= rd_gray_meta;
        cmd_load_meta <= cmd_is_load;
        cmd_load_sync <= cmd_load_meta;
    end
    wire [20:0] wr_count = gray2bin(wr_gray_sync);
    wire [20:0] last_read = gray2bin(rd_gray_sync);

    // Save ring and load buffer ports
    reg        ring_we = 0;
    reg  [7:0] ring_waddr = 0;
    reg [31:0] ring_wdata = 0;
    always @(posedge sys_clk) if (ring_we) sv_ring[ring_waddr] <= ring_wdata;
    reg  [7:0] ld_raddr = 0;
    reg [31:0] ld_q = 0;
    always @(posedge sys_clk) ld_q <= ld_buf[ld_raddr];

    // ss memory master (single 64-bit beats)
    assign mem.burstcnt = 8'd1;
    assign mem.byteenable = 8'hFF;
    reg mem_acquire = 0;
    assign mem.acquire = mem_acquire;
    reg [31:0] mem_addr = 0;
    reg [63:0] mem_wdata = 0;
    reg mem_read = 0, mem_write = 0;
    assign mem.addr = mem_addr;
    assign mem.wdata = mem_wdata;
    assign mem.read = mem_read;
    assign mem.write = mem_write;

    localparam [4:0]
        S_IDLE       = 5'd0,
        S_SAVE_REQ   = 5'd1,
        S_SAVE_RUN   = 5'd2,
        S_HDR_RD     = 5'd3,
        S_HDR_WAIT   = 5'd4,
        S_FILL_RD    = 5'd5,
        S_FILL_WAIT  = 5'd6,
        S_FILL_HI    = 5'd7,
        S_DRAIN_A    = 5'd8,
        S_DRAIN_B    = 5'd9,
        S_DRAIN_WR   = 5'd11,
        S_DRAIN_WAIT = 5'd12,
        S_LOAD_QUIET = 5'd13,
        S_LOAD_REQ   = 5'd14,
        S_LOAD_RUN   = 5'd15,
        S_FAIL       = 5'd16;
    reg [4:0] state = S_IDLE;

    reg        cmd_seen = 0, ld_start_seen = 0;
    reg        serving = 0;          // a save is in CRAM1 and being read out
    reg [20:0] fill_index = 0;       // next blob word (32-bit) to put in the ring
    reg [20:0] total_words = 0;      // blob size in 32-bit words
    reg        loading = 0;          // a blob is being written by APF
    reg        overrun = 0;          // APF got more than the buffer ahead of the copy
    reg [20:0] drain_index = 0;      // next blob word to copy to CRAM1
    reg [3:0]  settle = 0;
    reg [21:0] quiet = 0;            // ~84 ms without bridge writes
    reg [20:0] quiet_count = 0;
    reg [26:0] timeout = 0;          // ~2.7 s at 50 MHz
    reg [31:0] drain_lo = 0;
    reg [63:0] fill_data = 0;

    wire fill_room = fill_index + 21'd1 < last_read + 21'd256;
    wire fill_wanted = serving && fill_index < total_words && fill_room;
    wire [20:0] wr_ahead = wr_count - drain_index;
    wire drain_wanted = loading && settle == 0 && wr_count >= drain_index + 21'd2;

    task automatic fail;
        begin
            st_busy <= 0;
            st_ok <= 0;
            st_err <= 1;
            ss_do_save <= 0;
            ss_do_restore <= 0;
            mem_acquire <= 0;
            mem_read <= 0;
            mem_write <= 0;
            state <= S_IDLE;
        end
    endtask

    always @(posedge sys_clk) begin
        ring_we <= 0;
        if (settle != 0) settle <= settle - 1'b1;
        if (loading && settle == 0 && wr_ahead > 21'd256) overrun <= 1;

        // A write to word 0: a new blob is arriving.
        if (ld_start_sync[2] != ld_start_seen) begin
            ld_start_seen <= ld_start_sync[2];
            loading <= 1;
            overrun <= 0;
            serving <= 0;
            drain_index <= 0;
            settle <= 4'd15;
        end

        if (sys_reset) begin
            state <= S_IDLE;
            serving <= 0;
            loading <= 0;
            ss_do_save <= 0;
            ss_do_restore <= 0;
            mem_acquire <= 0;
            mem_read <= 0;
            mem_write <= 0;
            st_busy <= 0;
            cmd_seen <= cmd_sync[2];
            st_ack <= cmd_sync[2];
            ld_start_seen <= ld_start_sync[2];
        end else case (state)
            S_IDLE: begin
                mem_acquire <= 0;
                if (cmd_sync[2] != cmd_seen) begin
                    cmd_seen <= cmd_sync[2];
                    st_ack <= cmd_sync[2];
                    st_is_load <= cmd_load_sync;
                    st_busy <= 1;
                    st_ok <= 0;
                    st_err <= 0;
                    timeout <= 0;
                    quiet <= 0;
                    quiet_count <= wr_count;
                    if (cmd_load_sync) state <= S_LOAD_QUIET;
                    else if (!pgm_running) fail();
                    else begin
                        serving <= 0;
                        loading <= 0;
                        sv_epoch <= ~sv_epoch;
                        ss_do_save <= 1;
                        state <= S_SAVE_REQ;
                    end
                end else if (drain_wanted) begin
                    mem_acquire <= 1;
                    ld_raddr <= drain_index[7:0];
                    state <= S_DRAIN_A;
                end else if (fill_wanted) begin
                    mem_acquire <= 1;
                    state <= S_FILL_RD;
                end
            end

            // ---------------- save ----------------
            S_SAVE_REQ: begin
                timeout <= timeout + 1'b1;
                if (ss_state != 0) begin
                    ss_do_save <= 0;
                    state <= S_SAVE_RUN;
                end else if (&timeout) fail();
            end
            S_SAVE_RUN: begin
                timeout <= timeout + 1'b1;
                if (ss_state == 0) begin
                    mem_acquire <= 1;
                    state <= S_HDR_RD;
                end else if (&timeout) fail();
            end
            S_HDR_RD: if (!mem.busy) begin
                mem_addr <= MEM_BASE;
                mem_read <= 1;
                state <= S_HDR_WAIT;
            end
            S_HDR_WAIT: begin
                if (!mem.busy) mem_read <= 0;
                if (mem.rdata_ready) begin
                    // header: [31:0] save counter, [63:32] length in 32-bit words
                    // after the header (includes the end marker)
                    total_words <= {1'b0, mem.rdata[51:32]} + 21'd2;
                    st_size <= {mem.rdata[61:32], 2'b00} + 32'd8;
                    if (mem.rdata[63:52] != 0 || mem.rdata[51:32] == 0) fail();
                    else begin
                        fill_index <= 0;
                        serving <= 1;
                        mem_acquire <= 0;
                        state <= S_IDLE;
                    end
                end
            end
            S_FILL_RD: if (!mem.busy) begin
                mem_addr <= MEM_BASE + {fill_index[19:0], 2'b00};
                mem_read <= 1;
                state <= S_FILL_WAIT;
            end
            S_FILL_WAIT: begin
                if (!mem.busy) mem_read <= 0;
                if (mem.rdata_ready) begin
                    fill_data <= mem.rdata;
                    ring_we <= 1;
                    ring_waddr <= fill_index[7:0];
                    ring_wdata <= bswap(mem.rdata[31:0]);
                    state <= S_FILL_HI;
                end
            end
            S_FILL_HI: begin
                ring_we <= 1;
                ring_waddr <= fill_index[7:0] + 8'd1;
                ring_wdata <= bswap(fill_data[63:32]);
                fill_index <= fill_index + 21'd2;
                // The ring now holds the first 256 words (or the whole blob):
                // APF may start reading.
                if (st_busy && !st_is_load &&
                    (fill_index + 21'd2 >= 21'd256 || fill_index + 21'd2 >= total_words)) begin
                    st_busy <= 0;
                    st_ok <= 1;
                end
                mem_acquire <= 0;
                state <= S_IDLE;
            end

            // ---------------- load ----------------
            // Copy two buffered words into one CRAM1 word.
            S_DRAIN_A: begin
                ld_raddr <= drain_index[7:0] + 8'd1;
                state <= S_DRAIN_B;
            end
            S_DRAIN_B: begin
                drain_lo <= ld_q;                    // word drain_index
                state <= S_DRAIN_WR;                 // ld_q now holds word drain_index+1
            end
            S_DRAIN_WR: if (!mem.busy) begin
                mem_addr <= MEM_BASE + {drain_index[19:0], 2'b00};
                mem_wdata <= {bswap(ld_q), bswap(drain_lo)};
                mem_write <= 1;
                state <= S_DRAIN_WAIT;
            end
            S_DRAIN_WAIT: if (!mem.busy) begin
                mem_write <= 0;
                drain_index <= drain_index + 21'd2;
                mem_acquire <= 0;
                state <= (st_busy && st_is_load) ? S_LOAD_QUIET : S_IDLE;
            end
            // Load command: wait until APF has stopped writing and every word
            // has been copied, then restore.
            S_LOAD_QUIET: begin
                mem_acquire <= 0;
                timeout <= timeout + 1'b1;
                if (wr_count != quiet_count) begin
                    quiet_count <= wr_count;
                    quiet <= 0;
                end else if (!(&quiet)) quiet <= quiet + 1'b1;
                // APF writes the blob before it sends 0x00A4; should it come
                // first, wait for the blob (APF may pause between writes).
                if (&timeout || overrun) fail();
                else if (drain_wanted) begin
                    mem_acquire <= 1;
                    ld_raddr <= drain_index[7:0];
                    state <= S_DRAIN_A;
                end else if (loading && &quiet && settle == 0) begin
                    if (!pgm_running || wr_count < 21'd4 || {wr_count, 2'b00} > {1'b0, MAX_SIZE}) fail();
                    else begin
                        loading <= 0;
                        ss_do_restore <= 1;
                        timeout <= 0;
                        state <= S_LOAD_REQ;
                    end
                end
            end
            S_LOAD_REQ: begin
                timeout <= timeout + 1'b1;
                if (ss_state != 0) begin
                    ss_do_restore <= 0;
                    state <= S_LOAD_RUN;
                end else if (&timeout) fail();
            end
            S_LOAD_RUN: begin
                timeout <= timeout + 1'b1;
                if (ss_state == 0) begin
                    st_busy <= 0;
                    st_ok <= 1;
                    state <= S_IDLE;
                end else if (&timeout) fail();
            end

            default: fail();
        endcase
    end
endmodule
