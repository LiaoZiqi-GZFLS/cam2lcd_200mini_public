`timescale 1ns / 1ps
//=============================================================================
// tb_cmos_chain.v -- end-to-end proof of the black-screen FIX:
//   raw 8-bit OV5640-style stream -> cmos_8_16bit -> wr_buf -> ddr_wreq
// Expectation: one ddr_wdone per line (strobe-free envelope reaches x_cnt).
// GTP_CLKBUFG is stubbed as a pass-through buffer for iverilog.
//=============================================================================
module GTP_CLKBUFG (output CLKOUT, input CLKIN);
    assign CLKOUT = CLKIN;
endmodule

module tb_cmos_chain;
    localparam H_PIXELS   = 1280;
    localparam PCLK_PER_LINE = 2 * H_PIXELS;   // 8-bit bus, 2 pclk per pixel
    localparam LINE_GAP   = 376;               // hblank in pclk cycles (720p-ish)
    localparam LINES      = 12;
    localparam FRAMES     = 2;
    localparam H_NUM      = 1024;
    localparam KEEP_PX    = 1024;
    localparam CTRL_ADDR_WIDTH = 28;

    reg pclk = 0;
    always #5 pclk = ~pclk;                    // 100 MHz pclk
    reg ddr_clk = 0;
    always #5 ddr_clk = ~ddr_clk;

    reg rst_n = 0;
    reg [7:0] pdata = 0;
    reg href = 0;
    reg vs = 0;

    wire pixel_clk;
    wire de_o;
    wire [15:0] pdata_o;

    cmos_8_16bit dut (
        .pclk      ( pclk      ),
        .rst_n     ( rst_n     ),
        .pdata_i   ( pdata     ),
        .de_i      ( href      ),
        .vs_i      ( vs        ),
        .pixel_clk ( pixel_clk ),
        .de_o      ( de_o      ),
        .pdata_o   ( pdata_o   )
    );


    // ---- write-side column crop gate (mirror of cam2lcd2_top) ----
    reg [10:0] col_cnt;
    always @(posedge pixel_clk or negedge rst_n) begin
        if (!rst_n) col_cnt <= 11'd0;
        else if (!de_o) col_cnt <= 11'd0;
        else if (col_cnt < 11'd1024) col_cnt <= col_cnt + 11'd1;
    end
    wire de_gate = de_o & (col_cnt < 11'd1024);

    // envelope length checker: high cycles of de_gate between rises
    integer env_cnt = 0, env_bad = 0, env_lines = 0;
    reg de_gate_d;
    always @(posedge pixel_clk) begin
        de_gate_d <= de_gate;
        if (de_gate) env_cnt = env_cnt + 1;
        if (de_gate && !de_gate_d) env_cnt = 1;          // rise: start counting
        if (!de_gate && de_gate_d) begin                  // fall: check
            env_lines = env_lines + 1;
            if (env_cnt != KEEP_PX) env_bad = env_bad + 1;
        end
    end

    // ---- wr_buf downstream ----
    wire wreq;
    wire [27:0] waddr;
    wire [31:0] wlen;
    wire [255:0] wdata_w;
    reg  wdata_req = 0, wdone = 0;
    reg [3:0] st = 0;
    always @(posedge ddr_clk) begin
        if (!rst_n) begin st <= 0; wdata_req <= 0; wdone <= 0; end
        else begin
            wdata_req <= 0; wdone <= 0;
            case (st)
                0: if (wreq) st <= 1;
                1: st <= 2;
                2: begin wdata_req <= 1; st <= 3; end
                3: begin wdone <= 1; st <= 0; end
                default: st <= 0;
            endcase
        end
    end

    wr_buf #(
        .ADDR_WIDTH      ( CTRL_ADDR_WIDTH ),
        .ADDR_OFFSET     ( 32'd0           ),
        .H_NUM           ( H_NUM           ),
        .V_NUM           ( 720             ),
        .DQ_WIDTH        ( 32              ),
        .LEN_WIDTH       ( 32              ),
        .PIX_WIDTH       ( 16              ),
        .LINE_ADDR_WIDTH ( 22              ),
        .FRAME_CNT_WIDTH ( CTRL_ADDR_WIDTH - 22 )
    ) u_wr (
        .ddr_clk       ( ddr_clk    ),
        .ddr_rstn      ( rst_n      ),
        .wr_clk        ( pixel_clk  ),
        .wr_fsync      ( vs         ),   // NOTE: vs reg'd into pixel_clk by cmos chain in top; here vs is slow
        .wr_en         ( de_gate     ),
        .wr_data       ( pdata_o    ),
        .rd_bac        ( 1'b0       ),
        .ddr_wreq      ( wreq       ),
        .ddr_waddr     ( waddr      ),
        .ddr_wr_len    ( wlen       ),
        .ddr_wrdy      ( 1'b1       ),
        .ddr_wdone     ( wdone      ),
        .ddr_wdata     ( wdata_w    ),
        .ddr_wdata_req ( wdata_req  ),
        .frame_wcnt    (            ),
        .frame_wirq    (            )
    );

    integer wdone_cnt = 0;
    integer de_lines  = 0;
    reg de_o_d;
    always @(posedge ddr_clk) if (rst_n && wdone) wdone_cnt = wdone_cnt + 1;
    always @(posedge pixel_clk) begin
        de_o_d <= de_o;
        if (de_o && !de_o_d) de_lines = de_lines + 1;
    end

    // ---- stimulus: OV5640-style frames ----
    integer f, l, i;
    reg [7:0] byteval;
    initial begin
        repeat (10) @(posedge pclk);
        rst_n = 1;
        // warmup: 1st vs rise starts pixel_clk (cmos_8_16bit enble),
        // 2nd vs rise arms wr_buf wr_enable (wr_clk now running).
        repeat (2) begin
            vs = 1; href = 0; pdata = 0;
            repeat (400) @(posedge pclk);
            vs = 0;
            repeat (400) @(posedge pclk);
        end
        for (f = 0; f < FRAMES; f = f + 1) begin
            vs = 1; href = 0; pdata = 0;
            repeat (400) @(posedge pclk);   // vertical blanking (pclk)
            vs = 0;
            repeat (100) @(posedge pclk);
            for (l = 0; l < LINES; l = l + 1) begin
                href = 1;
                for (i = 0; i < PCLK_PER_LINE; i = i + 1) begin
                    pdata = i[7:0] ^ l[7:0];   // varying bytes
                    @(posedge pclk);
                end
                href = 0; pdata = 0;
                repeat (LINE_GAP) @(posedge pclk);
            end
        end
        repeat (500) @(posedge pclk);

        $display("=====================================================");
        $display(" de_o lines seen : %0d (expect %0d)", de_lines, FRAMES * LINES);
        $display(" ddr_wdone count : %0d (expect %0d = one per line)", wdone_cnt, FRAMES * LINES);
        $display(" env lines     : %0d, wrong-length envelopes: %0d (expect %0d lines all =%0d px)", env_lines, env_bad, FRAMES*LINES, KEEP_PX);
        if (de_lines == FRAMES * LINES && wdone_cnt == FRAMES * LINES && env_bad == 0 && env_lines == FRAMES * LINES)
            $display(" RESULT: PASS -- 1024-col cropped envelope, one DDR drain per line");
        else
            $display(" RESULT: FAIL");
        $display("=====================================================");
        $finish;
    end

    initial begin
        #10_000_000;
        $display("RESULT: FAIL -- timeout");
        $finish;
    end
endmodule
