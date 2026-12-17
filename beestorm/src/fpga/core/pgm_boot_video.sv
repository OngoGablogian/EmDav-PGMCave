`default_nettype none
// Loading screen, in the style of the Pocket's own: black, with a thin white
// progress bar near the bottom that fills from left to right (red if the ROM
// read fails). It has its own raster and is shown until the game draws
// something; the arcade board may be in reset meanwhile. It is always sent
// unrotated (scaler slot 2, rotation 0), so the bar runs along the bottom
// whatever Screen Rotation is set to; the game then gets the chosen slot.
// Also sends the scaler slot to APF after every line.
module pgm_boot_video (
    input wire clk_vid, show, read_error,
    input wire [7:0] progress,      // file offset in 256 KiB steps; 255 = loaded
    input wire [1:0] scaler_slot,   // clk_74a domain, quasi-static
    input wire [23:0] game_rgb,
    input wire game_de, game_hs, game_vs,
    output reg [23:0] video_rgb = 0,
    output reg video_de = 0, video_hs = 0, video_vs = 0
);
    localparam [1:0] BOOT_SLOT = 2'd2;   // video.json slot 2: rotation 0
    // Active picture: x 192-639, y 40-263 (448 x 224). The bar is 128 x 2
    // pixels, centred, 16 lines from the bottom: x 352-479, y 248-249.
    localparam [9:0] BAR_X = 10'd352;
    localparam [8:0] BAR_Y = 9'd248;

    reg [9:0] x = 0;
    reg [8:0] y = 0;
    reg [1:0] show_sync = 3;
    reg display_boot = 1;
    reg [7:0] progress_meta = 0, progress_sync = 0;
    reg [1:0] error_sync = 0;
    reg [1:0] slot_meta = 0, slot_sync = 0;
    // The games' files are 42-44 MB, so the offset only reaches ~170 of 255
    // before loading ends; x1.5 (saturating) lets the bar fill all the way.
    wire [8:0] scaled = {1'b0, progress_sync} + {2'b0, progress_sync[7:1]};
    wire [6:0] fill = scaled[8] ? 7'd127 : scaled[7:1];   // bar pixels lit, 0-127
    wire [9:0] bar_col = x - BAR_X;
    wire active = x >= 192 && y >= 40;
    wire on_bar = x >= BAR_X && x < BAR_X + 10'd128 && (y == BAR_Y || y == BAR_Y + 9'd1);
    wire lit = error_sync[1] || bar_col[6:0] < fill || progress_sync == 8'hff;
    wire [23:0] boot_rgb = !on_bar ? 24'h000000
                         : !lit ? 24'h3a3a3a
                         : error_sync[1] ? 24'hf04444 : 24'hffffff;
    wire next_de = display_boot ? active : game_de;
    wire [23:0] next_rgb = display_boot ? boot_rgb : game_rgb;
    wire [1:0] out_slot = display_boot ? BOOT_SLOT : slot_sync;
    always @(posedge clk_vid) begin
        show_sync <= {show_sync[0],show};
        error_sync <= {error_sync[0],read_error};
        progress_meta <= progress;
        progress_sync <= progress_meta;
        slot_meta <= scaler_slot;
        slot_sync <= slot_meta;
        if (x == 639) begin
            x <= 0;
            if (y == 263) begin
                y <= 0;
                display_boot <= show_sync[1];
            end else y <= y + 1'b1;
        end else x <= x + 1'b1;
        video_hs <= display_boot ? x == 63 : game_hs;
        video_vs <= display_boot ? x == 63 && y == 14 : game_vs;
        video_de <= next_de;
        // APF end-of-line word, on the first clock after DE falls:
        // [23:13] parameter (slot), [12:3] zero, [2:0] 0 = set scaler slot.
        // Zero elsewhere outside DE (zero also means slot 0).
        video_rgb <= next_de ? next_rgb : video_de ? {9'd0, out_slot, 13'd0} : 24'h0;
    end
endmodule
`default_nettype wire
