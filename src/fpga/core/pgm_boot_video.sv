`default_nettype none
// Independent raster for hardware bring-up. The arcade board may be in reset.
module pgm_boot_video (
    input wire clk_vid, show, read_error,
    input wire [9:0] status,
    input wire [7:0] progress,
    input wire clk_sys, diag_vector_seen, diag_fetch_seen,
    input wire [63:0] diag_vector_line,
    input wire [23:0] diag_fetch_addr,
    input wire diag_file_seen, diag_write_valid,
    input wire [63:0] diag_file_words, diag_write_words,
    input wire [23:0] game_rgb,
    input wire game_de, game_hs, game_vs,
    output reg [23:0] video_rgb = 0,
    output reg video_de = 0, video_hs = 0, video_vs = 0
);
    reg [9:0] x = 0;
    reg [8:0] y = 0;
    reg [6:0] frame_count = 0;
    reg [1:0] show_sync = 3;
    reg display_boot = 1;
    reg [9:0] status_meta = 0, lamps = 0;
    reg [7:0] progress_meta = 0, progress_sync = 0;
    reg [1:0] error_sync = 0;
    wire active = x >= 192 && y >= 40;
    wire [8:0] col = x - 10'd192;
    wire [7:0] row = y - 9'd40;
    wire [3:0] lamp_num = col[8:5] - 4'd2;
    // At frame start request a coherent snapshot. The source holds it steady
    // until the following frame; latch it after twenty full blanking lines.
    reg [2:0] request_sync = 0;
    reg [129:0] loader_snapshot = 0, loader_shown = 0;
    reg [89:0] snapshot = 0, shown = 0;
    always @(posedge clk_sys) begin
        request_sync <= {request_sync[1:0],frame_count[0]};
        if (request_sync[2] != request_sync[1]) begin
            loader_snapshot <= {diag_file_seen,diag_write_valid,diag_file_words,diag_write_words};
            snapshot <= {diag_vector_seen,diag_fetch_seen,diag_vector_line[15:0],
                         diag_vector_line[31:16],diag_vector_line[47:32],
                         diag_vector_line[63:48],diag_fetch_addr};
        end
    end
    always @(posedge clk_vid)
        if (y == 20 && x == 0) begin
            shown <= snapshot;
            loader_shown <= loader_snapshot;
        end
    // Upper row: initial stack pointer and PC (eight hex digits each).
    // Lower row: last acknowledged program-space word fetch (six digits).
    wire fetch_row = row >= 160;
    wire [3:0] digit_index = col[7:4] - 4'd6;
    wire file_row = row >= 16 && row < 32;
    wire write_row = row >= 112 && row < 128;
    wire [63:0] digits = file_row ? loader_shown[127:64] : write_row ? loader_shown[63:0] : fetch_row ? {shown[23:0],40'd0} : shown[87:24];
    wire [3:0] digit = digits[{~digit_index,2'b00} +: 4];
    reg [6:0] seg;
    always @* case (digit)
        0: seg=7'h3f; 1: seg=7'h06; 2: seg=7'h5b; 3: seg=7'h4f;
        4: seg=7'h66; 5: seg=7'h6d; 6: seg=7'h7d; 7: seg=7'h07;
        8: seg=7'h7f; 9: seg=7'h6f; 10: seg=7'h77; 11: seg=7'h7c;
        12: seg=7'h39; 13: seg=7'h5e; 14: seg=7'h79; default: seg=7'h71;
    endcase
    wire [3:0] gx=col[3:0], gy=row[3:0];
    wire hstroke=gx>=2 && gx<=8;
    wire upper=gy>=1 && gy<=6, lower=gy>=9 && gy<=14;
    wire ink = (hstroke && ((gy<=1 && seg[0]) || (gy>=7 && gy<=8 && seg[6]) ||
                            (gy>=14 && seg[3]))) ||
               (gx<=1 && ((upper && seg[5]) || (lower && seg[4]))) ||
               (gx>=9 && gx<=10 && ((upper && seg[1]) || (lower && seg[2])));
    wire vector_box=row>=32 && row<48 && col>=96 && col<352;
    wire fetch_box=row>=160 && row<176 && col>=96 && col<192;
    reg [23:0] color;
    always @* begin
        color = 24'h142234;
        if (ink && col >= 96 && col < 352 && (file_row || write_row))
            color = (file_row ? loader_shown[129] : loader_shown[128]) ? 24'h83d9ff : 24'h40546a;
        if (ink && (vector_box || fetch_box))
            color = (fetch_row ? shown[88] : shown[89]) ? 24'hf6d267 : 24'h40546a;
        if (row < 8) color = error_sync[1] ? 24'hf04444 : 24'h2683b8;
        if (row >= 64 && row < 100 && col >= 64 && col < 384 && col[4:0] < 25)
            color = lamps[lamp_num] ? 24'h43dd80 : 24'h40546a;
        if (row >= 132 && row < 150 && col >= 96 && col < 352)
            color = (col - 9'd96 < {1'b0,progress_sync}) ? 24'h43afff : 24'h344358;
        if (row >= 184 && row < 194 && col[8:3] == {1'b0,frame_count[5:1]})
            color = 24'hffffff;
    end
    always @(posedge clk_vid) begin
        status_meta <= status;
        lamps <= status_meta;
        show_sync <= {show_sync[0],show};
        error_sync <= {error_sync[0],read_error};
        progress_meta <= progress;
        progress_sync <= progress_meta;
        if (x == 639) begin
            x <= 0;
            if (y == 263) begin
                y <= 0;
                frame_count <= frame_count + 1'b1;
                display_boot <= show_sync[1];
            end else y <= y + 1'b1;
        end else x <= x + 1'b1;
        if (display_boot) begin
            video_rgb <= active ? color : 0;
            video_de <= active;
            video_hs <= x == 63;
            video_vs <= x == 63 && y == 14;
        end else begin
            video_rgb <= game_rgb;
            video_de <= game_de;
            video_hs <= game_hs;
            video_vs <= game_vs;
        end
    end
endmodule
`default_nettype wire