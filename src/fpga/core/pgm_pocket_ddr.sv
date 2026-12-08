// SPDX-License-Identifier: GPL-3.0-or-later
// EmDav, 2026. PGM runtime protection memory for Analogue Pocket.
// The MiSTer ddr_if addresses are byte addresses. Preserve their low 24 bits
// in CRAM0, keeping the ARM external ROM, IROM, IRAM, 022 and share windows
// disjoint. ROM download staging, video rotation and savestates are outside
// this controller's address space. The upstream caches issue multi-beat reads
// and single-beat, byte-masked writes. All requests are aligned to 8 bytes.
module pgm_pocket_ddr #(parameter logic [7:0] PAGE = 8'h3c) (
    input wire clk,
    input wire reset,
    ddr_if.from_host bus,
    output wire [21:16] cram0_a,
    inout wire [15:0] cram0_dq,
    input wire cram0_wait,          // asynchronous accesses use fixed tAA
    output wire cram0_clk,
    output wire cram0_adv_n,
    output wire cram0_cre,
    output wire cram0_ce0_n,
    output wire cram0_ce1_n,
    output wire cram0_oe_n,
    output wire cram0_we_n,
    output wire cram0_ub_n,
    output wire cram0_lb_n
);
    // Timing in clk cycles. At 50 MHz the read window is 100 ns and write
    // enable is low for 80 ns; CE is released between individual words.
    typedef enum logic [3:0] {
        POWER_UP, CONFIG_ADDRESS, CONFIG_STROBE, CONFIG_PULSE, CONFIG_HOLD, CONFIG_GAP,
        IDLE, ADDRESS, WRITE_ADDRESS, HOLD_ADDRESS, READ_DATA, WRITE_DATA, WRITE_HOLD, NEXT_WORD
    } state_t;
    state_t state = POWER_UP;
    logic [13:0] startup_count;
    logic [2:0] count;
    logic config_die;
    logic [22:0] word_addr;
    logic [1:0] lane;
    logic [7:0] beats;
    logic [63:0] write_data, read_data;
    logic [7:0] byte_enable;
    logic writing, mapped;
    wire config_access = state == CONFIG_ADDRESS || state == CONFIG_STROBE || state == CONFIG_PULSE || state == CONFIG_HOLD;
    wire setup_address = state == ADDRESS || state == WRITE_ADDRESS || state == HOLD_ADDRESS;
    wire write_drive = writing && (state == WRITE_DATA || state == WRITE_HOLD);
    wire mem_access = mapped && (setup_address || state == READ_DATA || write_drive);
    wire select_die = config_access ? config_die : word_addr[22];
    wire [1:0] enabled_lanes = writing ? byte_enable[lane*2+:2] : 2'b11;

    assign cram0_a = config_access ? 6'b001000 : word_addr[21:16];
    assign cram0_clk = 1'b0;
    assign cram0_cre = config_access;
    assign cram0_adv_n = !(state == CONFIG_ADDRESS || state == CONFIG_STROBE || (mapped && (state == ADDRESS || state == WRITE_ADDRESS)));
    assign cram0_ce0_n = !((config_access || mem_access) && !select_die);
    assign cram0_ce1_n = !((config_access || mem_access) && select_die);
    assign cram0_we_n = !(state == CONFIG_STROBE || state == CONFIG_PULSE ||
                           (mapped && writing && (state == WRITE_ADDRESS || state == HOLD_ADDRESS || state == WRITE_DATA)));
    // Float the multiplexed address for a full system cycle before the RAM
    // can drive DQ. Keep the original capture edge and request latency.
    logic read_enable = 1'b0;
    always_ff @(posedge clk) begin
        if (reset) read_enable <= 1'b0;
        else read_enable <= mapped && state == READ_DATA && count != 3'd4;
    end
    assign cram0_oe_n = !read_enable;
    assign {cram0_ub_n, cram0_lb_n} = config_access ? 2'b00 : ~enabled_lanes;
    assign cram0_dq = config_access ? 16'h9d1f :
                      (mapped && setup_address) ? word_addr[15:0] :
                      (mapped && write_drive) ? write_data[lane*16+:16] : 16'hzzzz;
    assign bus.busy = state != IDLE || reset;
    assign bus.rdata = read_data;

    always_ff @(posedge clk) begin
        bus.rdata_ready <= 0;
        if (reset) begin
            state <= POWER_UP;
            startup_count <= 0;
            config_die <= 0;
            mapped <= 0;
            writing <= 0;
            word_addr <= 0;
            lane <= 0;
        end else case (state)
            POWER_UP: begin
                startup_count <= startup_count + 1'b1;
                if (&startup_count) state <= CONFIG_ADDRESS;
            end
            CONFIG_ADDRESS: state <= CONFIG_STROBE;
            CONFIG_STROBE: begin
                count <= 0;
                state <= CONFIG_PULSE;
            end
            CONFIG_PULSE: begin
                count <= count + 1'b1;
                if (count == 3) state <= CONFIG_HOLD;
            end
            CONFIG_HOLD: state <= CONFIG_GAP;
            CONFIG_GAP: begin
                if (config_die) state <= IDLE;
                else begin
                    config_die <= 1;
                    state <= CONFIG_ADDRESS;
                end
            end
            IDLE: if (bus.read || bus.write) begin
                word_addr <= {bus.addr[23:3],2'b00};
                beats <= bus.read && bus.burstcnt != 0 ? bus.burstcnt : 8'd1;
                byte_enable <= bus.byteenable;
                write_data <= bus.wdata;
                mapped <= bus.addr[31:24] == PAGE;
                writing <= bus.write;
                lane <= 0;
                state <= ADDRESS;
            end
            ADDRESS: state <= writing ? WRITE_ADDRESS : HOLD_ADDRESS;
            WRITE_ADDRESS: state <= HOLD_ADDRESS;
            HOLD_ADDRESS: begin
                count <= 0;
                state <= writing ? WRITE_DATA : READ_DATA;
            end
            READ_DATA: begin
                count <= count + 1'b1;
                if (count == 4) begin
                    read_data[lane*16+:16] <= mapped ? cram0_dq : 16'h0000;
                    bus.rdata_ready <= lane == 3;
                    state <= NEXT_WORD;
                end
            end
            WRITE_DATA: begin
                count <= count + 1'b1;
                if (count == 3) state <= WRITE_HOLD;
            end
            WRITE_HOLD: state <= NEXT_WORD;
            NEXT_WORD: begin
                word_addr <= word_addr + 1'b1;
                lane <= lane + 1'b1;
                if (lane == 3) beats <= beats - 1'b1;
                state <= (lane == 3 && beats == 1) ? IDLE : ADDRESS;
            end
            default: state <= POWER_UP;
        endcase
    end
endmodule
