`timescale 1ns/1ps
// Frame-exact check for video_scale_nn: 1280x720 -> 1024x576.
//   output line j / pixel k  must equal  input line j+j/4 / pixel k+k/4
// Pixel value = {line[7:0], x[7:0]}, so the mapping is checked per pixel.
module tb_scale_nn;
    reg clk = 0, rst_n = 0, frame_rst = 0, de_in = 0;
    reg [15:0] pix_in = 0;
    wire de_out;
    wire [15:0] pix_out;

    always #5 clk = ~clk;

    video_scale_nn #(
        .IN_W(1280), .IN_H(720), .OUT_W(1024), .OUT_H(576)
    ) dut (
        .clk(clk), .rst_n(rst_n), .frame_rst(frame_rst),
        .de_in(de_in), .pix_in(pix_in),
        .de_out(de_out), .pix_out(pix_out)
    );

    // ---------------------------------------------------------- input driver
    reg [11:0] x;
    reg [9:0]  line;
    reg [7:0]  gap;
    reg [3:0]  sof_left;
    wire       frame_end = (x == 12'd1399) && (line == 10'd719) && (gap == 0);

    always @(posedge clk) begin
        if (!rst_n) begin
            x <= 0; line <= 0; gap <= 0; sof_left <= 0;
        end else begin
            if (sof_left != 0) sof_left <= sof_left - 1;
            if (frame_end) begin
                x <= 0; line <= 0; gap <= 8'd60; sof_left <= 4'd8;
            end else if (gap != 0) begin
                gap <= gap - 1;
            end else if (x == 12'd1399) begin
                x <= 0;
                line <= line + 10'd1;
            end else begin
                x <= x + 12'd1;
            end
        end
    end

    always @(*) begin
        de_in  = rst_n && (gap == 0) && (x < 12'd1280) && (sof_left == 0);
        pix_in = {line[7:0], x[7:0]};
    end
    always @(*) frame_rst = (sof_left != 0);

    // -------------------------------------------------------- output checker
    integer total = 0, olines = 0, oline = 0, ox = 0, errors = 0;
    integer linelen = 0;
    reg de_d;
    integer exp_line, exp_x;

    always @(posedge clk) begin
        de_d <= de_out;
        if (de_out) begin
            exp_line = oline + oline / 4;
            exp_x    = ox + ox / 4;
            if (pix_out !== {exp_line[7:0], exp_x[7:0]}) begin
                if (errors < 8)
                    $display("MISMATCH out(l=%0d,x=%0d) got %04h want %04h",
                             oline, ox, pix_out, {exp_line[7:0], exp_x[7:0]});
                errors = errors + 1;
            end
            total = total + 1;
            linelen = linelen + 1;
            if (ox == 1023) begin
                if (linelen != 1024) begin
                    $display("BAD LINE %0d length=%0d", oline, linelen);
                    errors = errors + 1;
                end
                ox = 0; linelen = 0;
                oline = oline + 1;
                olines = olines + 1;
            end else begin
                ox = ox + 1;
            end
        end
        if (olines == 576 && !de_out) begin
            $display("TOTAL pix=%0d lines=%0d errors=%0d", total, olines, errors);
            if (errors == 0 && total == 589824) $display("NN_SCALE PASS");
            else                                $display("NN_SCALE FAIL");
            $finish;
        end
        if (total > 600000) begin
            $display("TIMEOUT total=%0d lines=%0d", total, olines);
            $finish;
        end
    end

    initial begin
        repeat (5) @(posedge clk);
        @(negedge clk);
        rst_n = 1;
        #20000000;
        $display("TIMEOUT (sim) total=%0d lines=%0d", total, olines);
        $finish;
    end
endmodule
