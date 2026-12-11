`timescale 1ns / 1ps
// tb_cmos_align v2 (clean): byte-pairing phase test.
//   - byte bus free-runs +1 every pclk (v1 froze it while waiting -> false guilty)
//   - rst_n releases MID-LINE at odd byte offset (worst-case startup)
//   - shadow monitor records the true first byte of each line at the exact
//     edge the dut consumes it -> expected pixel0 = {T0, T0+1}
//   - dut's first output pixels sampled at de_o rise (+0/+1/+2 pixel_clk)
// Run against FIXED cmos_8_16bit (per-line re-anchor)  -> expect PASS
// Run against ORIGINAL (anchor only on rst_n)           -> expect FAIL
module tb_cmos_align;
    reg pclk = 0;
    always #5 pclk = ~pclk;

    reg rst_n = 0;
    reg href = 0;
    reg vs = 0;
    reg [7:0] byte_cnt = 0;

    always @(posedge pclk) byte_cnt <= byte_cnt + 1'b1;   // bus NEVER frozen

    wire pixel_clk, de_o;
    wire [15:0] pdata_o;
    cmos_8_16bit dut (
        .pclk(pclk), .rst_n(rst_n),
        .pdata_i(byte_cnt), .de_i(href), .vs_i(vs),
        .pixel_clk(pixel_clk), .de_o(de_o), .pdata_o(pdata_o)
    );

    // shadow: true first byte dut consumes on each line's first href cycle
    reg href_d = 0;
    reg [7:0] t0 = 0;
    always @(posedge pclk) begin
        href_d <= href;
        if (href && !href_d)
            t0 <= byte_cnt;          // bus value visible at this edge = dut's byte0
    end

    localparam LINE_PX   = 1280;
    localparam LINE_HIGH = 2560;   // pclk cycles href held (1280 px x 2 bytes)
    localparam BLANK     = 600;    // real blanking: de_o must FALL between lines
    localparam LINES     = 5;

    integer l, errs, i, matched;
    reg [15:0] exp_first;
    reg [15:0] s0, s1, s2;

    initial begin
        errs = 0;
        repeat (5) @(posedge pclk);
        // release mid-line at an odd byte position
        href = 1;
        repeat (1001) @(posedge pclk);
        rst_n = 1;
        vs = 1; repeat (3) @(posedge pclk); vs = 0;   // hold >1 cycle: avoid
                                                      // blocking-assign race at posedge
        repeat (4) begin
            @(posedge pclk); #1;
            $display("DBG edge: vs_i=%b vs_i_reg=%b enble=%b rst_n=%b", dut.vs_i, dut.vs_i_reg, dut.enble, rst_n);
        end
        repeat (LINE_HIGH - 1001) @(posedge pclk);
        href = 0;
        repeat (600) @(posedge pclk);

        $display("DBG after release: enble=%b div=%b de_i_r=%b de_i_r1=%b de1=%b",
                 dut.enble, dut.pclk_IOCLKBUF_div, dut.de_i_r, dut.de_i_r1, dut.de_out1);
        for (l = 0; l < LINES; l = l + 1) begin
            @(posedge pclk);
            href <= 1'b1;
            $display("DBG line%0d href rise: enble=%b de1=%b t0=%h", l, dut.enble, dut.de_out1, t0);
            // de_o must be LOW before this line's rise (600-cycle blank guarantees it)
            matched = 0;
            i = 0;
            while (!de_o && i < 4 * (LINE_HIGH + BLANK)) begin
                @(posedge pixel_clk); i = i + 1;
            end
            s0 = pdata_o; @(posedge pixel_clk);
            s1 = pdata_o; @(posedge pixel_clk);
            s2 = pdata_o;
            exp_first = {t0, t0 + 8'd1};
            if (s0 === exp_first || s1 === exp_first || s2 === exp_first)
                matched = 1;
            if (!matched) begin
                $display("LINE %0d FAIL: exp=%h samples=%h/%h/%h t0=%h",
                         l, exp_first, s0, s1, s2, t0);
                errs = errs + 1;
            end else
                $display("LINE %0d PASS: first pixel=%h (t0=%h)", l, exp_first, t0);
            repeat (LINE_HIGH) @(posedge pclk);
            href <= 1'b0;
            repeat (BLANK) @(posedge pclk);
        end

        if (errs == 0) $display("RESULT: PASS -- pairing anchored per line after mid-line rst release");
        else           $display("RESULT: FAIL (%0d/%0d lines mispaired)", errs, LINES);
        $finish;
    end

    initial begin
        #20_000_000;
        $display("RESULT: FAIL -- timeout");
        $finish;
    end
endmodule

module GTP_CLKBUFG (output CLKOUT, input CLKIN);
    assign CLKOUT = CLKIN;
endmodule
