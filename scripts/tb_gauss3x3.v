`timescale 1ns/1ps
// 3x3 Gaussian unit test (64x48 RGB888), golden model from scripts/golden_gauss.py.
// Pass 1 : enable=1, compare against gauss_golden.hex (W*H pixels, flush row included).
// Pass 2 : enable=0, same timing, output must equal the input raster (bypass).
// Both passes: the flush row 47 only starts after a one-cycle flush_start pulse
// that stands in for the top's "first active pixel of panel row 587"; it is
// issued after the last input line, its tail drain and an inter-line gap.
module tb_gauss3x3;
    parameter W = 64, H = 48;
    reg clk = 0, rst_n = 0, frame_rst = 0, de_in = 0, enable = 1;
    reg flush_start = 0;
    reg [15:0] pix_in = 0;
    wire de_out;
    wire [23:0] pix_out;
    reg [15:0] in_mem  [0:W*H-1];
    reg [23:0] gold    [0:W*H-1];
    reg [23:0] out_mem [0:W*H-1];

    function [23:0] exp565(input [15:0] p);
        reg [7:0] r8, g8, b8;
        begin
            r8 = {p[15:11], p[15:13]};
            g8 = {p[10:5],  p[10:9]};
            b8 = {p[4:0],   p[4:2]};
            exp565 = {r8, g8, b8};
        end
    endfunction

    video_gauss3x3 #(.W(W), .LINE_COUNT(H)) dut (
        .clk(clk), .rst_n(rst_n), .frame_rst(frame_rst),
        .flush_start(flush_start),
        .de_in(de_in), .pix_in(pix_in), .enable(enable),
        .de_out(de_out), .pix_out(pix_out)
    );
    always #9.63 clk = ~clk; // 51.9MHz

    integer i, l, x, outp, extra, errs, berrs, xbad, ndiff;

    // advance one clock and sample the registered output (after the edge)
    task tick;
        begin
            @(posedge clk); #1;
            if (de_out) begin
                if (outp < W*H) out_mem[outp] = pix_out;
                else            extra = extra + 1;
                outp = outp + 1;
            end
        end
    endtask

    task do_reset;
        begin
            rst_n = 0; frame_rst = 0; de_in = 0; pix_in = 0; flush_start = 0;
            repeat (5) @(posedge clk);
            rst_n = 1;
            repeat (3) @(posedge clk);
            frame_rst = 1; @(posedge clk); frame_rst = 0;
            repeat (5) @(posedge clk);
        end
    endtask

    // stream one W*H frame; drains the flush line and flags any surplus pixel
    task run_frame;
        integer tl;
        begin
            outp = 0; extra = 0;
            flush_start = 0;
            for (l = 0; l < H; l = l + 1) begin
                for (x = 0; x < W; x = x + 1) begin
                    de_in = 1; pix_in = in_mem[l*W + x];
                    tick;
                end
                de_in = 0;
                repeat (16) tick;
            end
            // last input line + its tail are done: the filter is parked with
            // flush_pending set. Emulate the top's flush_start (first active
            // pixel of panel row 587) after a realistic inter-line gap.
            repeat (192) tick;
            flush_start = 1;
            tick;
            flush_start = 0;
            // drain: flush line + last output pixel of the last full row
            tl = 0;
            while ((outp < W*H) && (tl < 4*W + 64)) begin
                tick; tl = tl + 1;
            end
            repeat (2*W) tick; // anything extra shows up as surplus
        end
    endtask

    initial begin
        $readmemh("gauss_in.hex", in_mem);
        $readmemh("gauss_golden.hex", gold);
        errs = 0; berrs = 0;

        // guard: a failed $readmemh leaves X in both memories and would make
        // every X !== X comparison pass vacuously
        xbad = 0;
        for (i = 0; i < W*H; i = i + 1) begin
            if (^in_mem[i] === 1'bx) xbad = xbad + 1;
            if (^gold[i]   === 1'bx) xbad = xbad + 1;
        end
        ndiff = 0;
        for (i = 0; i < W*H; i = i + 1)
            if (in_mem[i] !== gold[i]) ndiff = ndiff + 1;
        if ((xbad != 0) || (ndiff == 0)) begin
            $display("VECTORS BAD x=%0d diff=%0d (missing gauss_in.hex / gauss_golden.hex?)",
                     xbad, ndiff);
            errs = errs + 1;
            berrs = berrs + 1;
        end else begin
            $display("VECTORS ok diff=%0d", ndiff);
        end

        // ---- pass 1: filtered ----
        enable = 1;
        do_reset;
        run_frame;
        $display("OUT=%0d exp=%0d extra=%0d", outp, W*H, extra);
        if (outp != W*H || extra != 0) errs = errs + 1;
        for (i = 0; i < W*H; i = i + 1)
            if (out_mem[i] !== gold[i]) begin
                if (errs < 8) $display("MISMATCH i=%0d got=%06x exp=%06x", i, out_mem[i], gold[i]);
                errs = errs + 1;
            end
        if (errs == 0) $display("GAUSS PASS");
        else           $display("GAUSS FAIL errs=%0d", errs);

        // ---- pass 2: bypass (same timing, output = input raster) ----
        enable = 0;
        do_reset;
        run_frame;
        $display("BYPASS OUT=%0d exp=%0d extra=%0d", outp, W*H, extra);
        if (outp != W*H || extra != 0) berrs = berrs + 1;
        for (i = 0; i < W*H; i = i + 1)
            if (out_mem[i] !== exp565(in_mem[i])) begin
                if (berrs < 8) $display("BYPASS MISMATCH i=%0d got=%06x exp=%06x", i, out_mem[i], exp565(in_mem[i]));
                berrs = berrs + 1;
            end
        if (berrs == 0) $display("BYPASS PASS");
        else            $display("BYPASS FAIL errs=%0d", berrs);

        $finish;
    end
endmodule
