// SPDX-License-Identifier: GPL-3.0-or-later
// AS6C2016-55BIN; system clock 50 MHz. The IGS023 DMA holds each address
// through four clocks; the 68000 is held using DTACK until read or write ends.
module pgm_work_sram(
    input wire clk, reset, power_reset, dma, cpu_selected,
    input wire [15:0] address, cpu_wdata,
    input wire [1:0] write_lanes,
    output wire [15:0] q, output wire wait_cpu, output logic ready = 0,
    output wire [16:0] sram_a, inout wire [15:0] sram_dq,
    output wire sram_oe_n, sram_we_n, sram_ub_n, sram_lb_n
);
    typedef enum logic [2:0] {IDLE, READ_WORD, SETUP_WRITE, WRITE_WORD,
                             HOLD_WRITE, DONE} state_t;
    state_t state = IDLE;
    logic [1:0] count, lanes;
    logic [15:0] clear_addr;
    logic [15:0] latched_addr, latched_write, latched_read;
    wire reading = ready && (dma || state == READ_WORD);
    wire writing = state == SETUP_WRITE || state == WRITE_WORD || state == HOLD_WRITE;
    assign sram_a = {1'b0, !ready ? clear_addr : dma ? address : latched_addr};
    assign sram_dq = writing ? (ready ? latched_write : 16'd0) : 16'bz;
    assign sram_oe_n = !reading;
    assign sram_we_n = state != WRITE_WORD;
    assign {sram_ub_n,sram_lb_n} = reading ? 2'b00 : writing ? (ready ? ~lanes : 2'b00) : 2'b11;
    assign q = dma ? sram_dq : latched_read;
    assign wait_cpu = !dma && cpu_selected && state != DONE;

    always_ff @(posedge clk) begin
        if (power_reset) begin
            state <= IDLE;
            clear_addr <= 0;
            ready <= 0;
        end else if (reset && ready) state <= IDLE;
        else case (state)
            IDLE: if (!ready) begin
                count <= 0;
                state <= SETUP_WRITE;
            end else if (cpu_selected && !dma) begin
                latched_addr <= address;
                latched_write <= cpu_wdata;
                lanes <= write_lanes;
                count <= 0;
                state <= |write_lanes ? SETUP_WRITE : READ_WORD;
            end
            READ_WORD: begin
                count <= count+1'b1;
                if (count == 3) begin
                    latched_read <= sram_dq;
                    state <= DONE;
                end
            end
            SETUP_WRITE: state <= WRITE_WORD;
            WRITE_WORD: begin
                count <= count+1'b1;
                if (count == 2) state <= HOLD_WRITE;
            end
            HOLD_WRITE: if (!ready) begin
                clear_addr <= clear_addr+1'b1;
                count <= 0;
                if (&clear_addr) begin
                    ready <= 1;
                    state <= IDLE;
                end else state <= SETUP_WRITE;
            end else state <= DONE;
            DONE: if (!cpu_selected) state <= IDLE;
            default: state <= IDLE;
        endcase
    end
endmodule
