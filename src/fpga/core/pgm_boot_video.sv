`default_nettype none
// Loading screen: a progress bar (and a red top stripe if the ROM read
// fails) on its own raster, shown until the game draws something. The
// arcade board may be in reset meanwhile.
module pgm_boot_video (
    input wire clk_vid, show, read_error,
    input wire [7:0] progress,
    input wire [23:0] game_rgb,
    input wire game_de, game_hs, game_vs,
    output reg [23:0] video_rgb = 0,
    output reg video_de = 0, video_hs = 0, video_vs = 0
);
    reg [9:0] x = 0;
    reg [8:0] y = 0;
    reg [1:0] show_sync = 3;
    reg display_boot = 1;
    reg [7:0] progress_meta = 0, progress_sync = 0;
    reg [1:0] error_sync = 0;
    wire active = x >= 192 && y >= 40;
    wire [8:0] col = x - 10'd192;
    wire [7:0] row = y - 9'd40;
    reg [23:0] color;
    always @* begin
        color = 24'h142234;
        if (row < 8) color = error_sync[1] ? 24'hf04444 : 24'h2683b8;
        if (row >= 132 && row < 150 && col >= 96 && col < 352)
            color = (col - 9'd96 < {1'b0,progress_sync}) ? 24'h43afff : 24'h344358;
    end
    always @(posedge clk_vid) begin
        show_sync <= {show_sync[0],show};
        error_sync <= {error_sync[0],read_error};
        progress_meta <= progress;
        progress_sync <= progress_meta;
        if (x == 639) begin
            x <= 0;
            if (y == 263) begin
                y <= 0;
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
