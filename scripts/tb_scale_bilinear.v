`timescale 1ns/1ps
module tb_scale_bilinear;
    parameter IN_W = 80, IN_H = 60, OUT_W = 64, OUT_H = 48;
    parameter SKIP_GOLDEN = 0;

    reg clk = 0, rst_n = 0, frame_rst = 0, de_in = 0;
    reg [15:0] pix_in = 0;
    wire de_out;
    wire [15:0] pix_out;
    reg [15:0] in_mem  [0:IN_W*IN_H-1];
    reg [15:0] gold    [0:OUT_W*OUT_H-1];
    reg [15:0] out_mem [0:OUT_W*OUT_H-1];

    video_scale_bilinear #(.IN_W(IN_W), .IN_H(IN_H), .OUT_W(OUT_W), .OUT_H(OUT_H)) dut (
        .clk(clk), .rst_n(rst_n), .frame_rst(frame_rst),
        .de_in(de_in), .pix_in(pix_in), .de_out(de_out), .pix_out(pix_out)
    );
    always #11.9 clk = ~clk; // ~42MHz

    integer i, l, x, outp, line_px, out_lines, errs, bk;
    initial begin
        $readmemh("scale_in.hex", in_mem);
        if (!SKIP_GOLDEN) $readmemh("scale_golden.hex", gold);
        outp = 0; out_lines = 0; line_px = 0; errs = 0;
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);
        frame_rst = 1; @(posedge clk); frame_rst = 0;
        repeat (5) @(posedge clk);
        for (l = 0; l < IN_H; l = l + 1) begin
            for (x = 0; x < IN_W; x = x + 1) begin
                de_in = 1; pix_in = in_mem[l*IN_W + x];
                @(posedge clk); #1;
                if (de_out) begin
                    if (outp < OUT_W*OUT_H) out_mem[outp] = pix_out;
                    outp = outp + 1; line_px = line_px + 1;
                end
            end
            de_in = 0;
            // outputs start a few cycles into blanking: keep sampling, then drain
            for (bk = 0; bk < 40; bk = bk + 1) begin
                if (de_out) begin
                    if (outp < OUT_W*OUT_H) out_mem[outp] = pix_out;
                    outp = outp + 1; line_px = line_px + 1;
                end
                @(posedge clk); #1;
            end
            while (de_out) begin
                if (outp < OUT_W*OUT_H) out_mem[outp] = pix_out;
                outp = outp + 1; line_px = line_px + 1;
                @(posedge clk); #1;
            end
            if (line_px != 0) begin
                if (line_px != OUT_W) begin
                    $display("FAIL line %0d px=%0d exp=%0d", out_lines, line_px, OUT_W);
                    errs = errs + 1;
                end
                out_lines = out_lines + 1; line_px = 0;
            end
        end
        repeat (3000) @(posedge clk); #1;
        while (de_out) begin
            if (outp < OUT_W*OUT_H) out_mem[outp] = pix_out;
            outp = outp + 1; line_px = line_px + 1;
            @(posedge clk); #1;
        end
        if (line_px != 0) begin
            if (line_px != OUT_W) begin
                $display("FAIL tail line px=%0d exp=%0d", line_px, OUT_W);
                errs = errs + 1;
            end
            out_lines = out_lines + 1; line_px = 0;
        end
        $display("OUT_PIX=%0d OUT_LINES=%0d exp_pix=%0d exp_lines=%0d",
                 outp, out_lines, OUT_W*OUT_H, OUT_H);
        if (outp != OUT_W*OUT_H || out_lines != OUT_H) errs = errs + 1;
        if (!SKIP_GOLDEN) begin
            for (i = 0; i < OUT_W*OUT_H; i = i + 1)
                if (out_mem[i] !== gold[i]) begin
                    if (errs < 8)
                        $display("MISMATCH i=%0d got=%04x exp=%04x", i, out_mem[i], gold[i]);
                    errs = errs + 1;
                end
        end
        if (errs == 0) $display("SCALE PASS");
        else           $display("SCALE FAIL errs=%0d", errs);
        $finish;
    end
endmodule
