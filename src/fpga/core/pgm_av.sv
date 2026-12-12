// Pocket scaler and serial audio output for the IGS023 and ICS2115.
`default_nettype none
module pgm_av (
    input wire clk_sys, clk_74a, clk_vid, clk_vid_90,
    input wire core_hb, core_vb, core_hs, core_vs,
    input wire [7:0] core_r, core_g, core_b,
    input wire [15:0] pcm,
    input wire blank,   // black picture (while a Memory is being loaded)
    input wire mute,    // silence (while paused or saving/loading a Memory)
    output wire video_rgb_clock, video_rgb_clock_90, video_skip,
    output reg video_de = 0, video_hs = 0, video_vs = 0,
    output reg [23:0] video_rgb = 0,
    output reg audio_mclk = 0, audio_dac = 0, audio_lrck = 0
);
    assign video_rgb_clock = clk_vid;
    assign video_rgb_clock_90 = clk_vid_90;
    assign video_skip = 0;

    // Both clocks come from the same PLL. Move the PGM outputs halfway
    // between system rising edges, then capture one pixel every 5 cycles.
    reg [27:0] pixel = 0;
    always @(negedge clk_sys)
        pixel <= {core_vs, core_hs, core_vb, core_hb, blank ? 24'h0 : {core_r, core_g, core_b}};

    reg hs_last = 0, vs_last = 0;
    always @(posedge clk_vid) begin
        hs_last <= pixel[26];
        vs_last <= pixel[27];
        video_vs <= pixel[27] && !vs_last;
        video_hs <= pixel[26] && !hs_last;
        video_de <= !pixel[25] && !pixel[24];
        video_rgb <= (pixel[25] || pixel[24]) ? 24'h0 : pixel[23:0];
    end

    // Hold one signed PCM word stable across the domain crossing, and
    // duplicate it into the two Pocket I2S channels.
    reg request = 0, ack = 0;
    reg [2:0] request_sync = 0, ack_sync = 0;
    reg [15:0] held_sample = 0, next_sample = 0, frame_sample = 0;
    always @(posedge clk_sys) begin
        request_sync <= {request_sync[1:0], request};
        if (request_sync[2] != ack) begin
            held_sample <= mute ? 16'h0 : pcm;
            ack <= request_sync[2];
        end
    end

    // 74.25 MHz -> 12.288 MHz MCLK; 64 serial bits per 48 kHz frame.
    reg [16:0] phase = 0;
    reg [1:0] divider = 0;
    reg [4:0] bit_count = 0;
    reg [15:0] shift = 0;
    always @(posedge clk_74a) begin
        ack_sync <= {ack_sync[1:0], ack};
        if (ack_sync[2] != ack_sync[1])
            next_sample <= held_sample;
        if (phase >= 17'd49674) begin
            phase <= phase - 17'd49674;
            audio_mclk <= !audio_mclk;
            if (!audio_mclk) begin
                divider <= divider + 1'b1;
                if (&divider) begin
                    bit_count <= bit_count + 1'b1;
                    audio_dac <= shift[15];
                    shift <= {shift[14:0], 1'b0};
                    if (&bit_count) begin
                        audio_lrck <= !audio_lrck;
                        if (audio_lrck) begin
                            frame_sample <= next_sample;
                            shift <= next_sample;
                            request <= !request;
                        end else
                            shift <= frame_sample;
                    end
                end
            end
        end else
            phase <= phase + 17'd24576;
    end
endmodule
`default_nettype wire
