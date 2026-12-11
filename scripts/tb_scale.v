// Count video_scale_down output pixels per input frame: expect exactly 512*600 = 307200.
`timescale 1ns/1ps
module tb_scale;
    reg clk = 0, rst_n = 0, vs_n = 0, valid = 0;
    reg [15:0] din = 16'hA5A5;
    wire [15:0] dout;
    wire dout_valid, ready;
    always #4 clk = ~clk;   // 125MHz-ish camera clock

    video_scale_down #(.PIX_DATA_WIDTH(16)) dut (
        .video_clk(clk), .rst_n(rst_n), .frame_sync_n(vs_n),
        .video_data_in(din), .video_data_valid(valid),
        .video_data_out(dout), .video_data_out_valid(dout_valid),
        .video_ready(1'b1),
        .video_width_in(16'd1280), .video_height_in(16'd720),
        .video_width_out(16'd1024), .video_height_out(16'd600)
    );

    integer out_cnt = 0, frames = 0, x, y;
    reg [31:0] first_cnt = 0;
    always @(posedge clk) if (dout_valid) out_cnt = out_cnt + 1;

    task cam_frame;
        begin
            // vsync pulse then active video 1280x720
            vs_n <= 1'b0; valid <= 1'b0;
            repeat (50) @(posedge clk);
            vs_n <= 1'b1;
            repeat (50) @(posedge clk);
            for (y = 0; y < 720; y = y + 1)
                for (x = 0; x < 1280; x = x + 1) begin
                    valid <= 1'b1; @(posedge clk);
                end
            valid <= 1'b0;
            repeat (200) @(posedge clk);
        end
    endtask

    initial begin
        repeat (10) @(posedge clk); rst_n = 1;
        repeat (10) @(posedge clk);
        repeat (3) begin
            out_cnt = 0;
            cam_frame;
            $display("FRAME %0d: output pixels = %0d (expect 614400) %s",
                     frames, out_cnt, (out_cnt == 614400) ? "OK" : "MISMATCH");
            frames = frames + 1;
        end
        $finish;
    end
endmodule
