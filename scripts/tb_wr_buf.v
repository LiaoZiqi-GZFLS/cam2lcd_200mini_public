`timescale 1ns / 1ps
//=============================================================================
// tb_wr_buf.v -- A/B root-cause experiment for cam2lcd v2 black screen.
//
// Hypothesis: wr_buf's DDR drain trigger (rd_pulse) requires x_cnt to
// accumulate > H_NUM-20, i.e. wr_en must be a CONTINUOUS per-line envelope
// (the contract of the tutorial sources: HDMI de_in / sobel_de / cmos_8_16bit
// de_o). camera_data.v's wf_wr_en = add_cnt_h && cnt_h[0] is a 50%-duty
// STROBE (one pulse per assembled 16-bit pixel) => x_cnt oscillates 0/1 =>
// rd_pulse never fires => zero DDR writes => black screen.
//
//   CASE A: camera-style strobe  -> expect ddr_wreq count == 0
//   CASE B: line envelope        -> expect ddr_wreq count == #lines
//
// Real wr_buf + real IP RAM model (ip/wr_fram_buf) are instantiated twice,
// identical clocks/reset; only the wr_en pattern differs.
//=============================================================================
//=============================================================================
// Behavioral stub of the wr_fram_buf line RAM (same interface as the Pango
// IP wrapper: 32b write port / 256b read port). Contents don't matter for
// the A/B verdict (ddr_wreq counts), so no DRM primitive needed.
//=============================================================================
module wr_fram_buf (
    input  [31:0]  wr_data,
    input  [11:0]  wr_addr,
    input          wr_en,
    input          wr_clk,
    input          wr_rst,
    output [255:0] rd_data,
    input  [8:0]   rd_addr,
    input          rd_clk,
    input          rd_rst
);
    reg [31:0] mem [0:4095];
    integer k;
    initial for (k = 0; k < 4096; k = k + 1) mem[k] = 32'd0;
    always @(posedge wr_clk) if (wr_en) mem[wr_addr] <= wr_data;
    assign rd_data = { mem[{rd_addr,3'd7}], mem[{rd_addr,3'd6}],
                       mem[{rd_addr,3'd5}], mem[{rd_addr,3'd4}],
                       mem[{rd_addr,3'd3}], mem[{rd_addr,3'd2}],
                       mem[{rd_addr,3'd1}], mem[{rd_addr,3'd0}] };
endmodule

module tb_wr_buf;
    localparam H_NUM = 1280;
    localparam V_NUM = 720;
    localparam LINES_PER_FRAME = 40;      // shortened frames (V_NUM unused by wr_buf)
    localparam FRAMES = 2;
    localparam CTRL_ADDR_WIDTH = 15 + 3 + 10; // 28 (matches top)
    localparam LINE_GAP = 80;             // cycles of wr_en low between lines

    reg wr_clk = 0;                       // camera pixel side stand-in
    reg ddr_clk = 0;                      // DDR AXI side stand-in
    always #10 wr_clk = ~wr_clk;          // 50 MHz
    always #5  ddr_clk = ~ddr_clk;        // 100 MHz

    reg ddr_rstn = 0;

    // per-DUT stimulus
    reg  fsync_A = 0, en_A = 0;
    reg  fsync_B = 0, en_B = 0;
    reg  [15:0] data_A = 0, data_B = 0;

    // DUT A outputs
    wire wreq_A, wdone_A_in;
    wire [27:0] waddr_A;
    wire [31:0] wlen_A;
    wire [255:0] wdata_A;
    // DUT B outputs
    wire wreq_B;
    wire [27:0] waddr_B;
    wire [31:0] wlen_B;
    wire [255:0] wdata_B;

    // ---- DDR-side consumer stub (models wr_rd_ctrl_top handshake) ----
    // ddr_wrdy always ready; on wreq: 3-cycle latency then one wdata_req
    // pulse (clears ddr_wr_req) then one wdone pulse (advances rd_cnt).
    reg        wdata_req_A = 0, wdone_A = 0;
    reg        wdata_req_B = 0, wdone_B = 0;
    reg [3:0]  st_A = 0, st_B = 0;
    always @(posedge ddr_clk) begin
        if (!ddr_rstn) begin
            st_A <= 0; wdata_req_A <= 0; wdone_A <= 0;
        end else begin
            wdata_req_A <= 0; wdone_A <= 0;
            case (st_A)
                0: if (wreq_A) st_A <= 1;
                1: st_A <= 2;
                2: begin wdata_req_A <= 1; st_A <= 3; end
                3: begin wdone_A <= 1; st_A <= 0; end
                default: st_A <= 0;
            endcase
        end
    end
    always @(posedge ddr_clk) begin
        if (!ddr_rstn) begin
            st_B <= 0; wdata_req_B <= 0; wdone_B <= 0;
        end else begin
            wdata_req_B <= 0; wdone_B <= 0;
            case (st_B)
                0: if (wreq_B) st_B <= 1;
                1: st_B <= 2;
                2: begin wdata_req_B <= 1; st_B <= 3; end
                3: begin wdone_B <= 1; st_B <= 0; end
                default: st_B <= 0;
            endcase
        end
    end

    // ---- event counters ----
    integer wreq_cnt_A = 0, wdone_cnt_A = 0;
    integer wreq_cnt_B = 0, wdone_cnt_B = 0;
    integer xcnt_max_A = 0, xcnt_max_B = 0;
    always @(posedge ddr_clk) if (ddr_rstn) begin
        if (wreq_A) wreq_cnt_A = wreq_cnt_A + 1;
        if (wdone_A) wdone_cnt_A = wdone_cnt_A + 1;
        if (wreq_B) wreq_cnt_B = wreq_cnt_B + 1;
        if (wdone_B) wdone_cnt_B = wdone_cnt_B + 1;
    end

    // ---- two identical wr_buf instances, differ only in wr_en pattern ----
    wr_buf #(
        .ADDR_WIDTH      ( CTRL_ADDR_WIDTH ),
        .ADDR_OFFSET     ( 32'd0           ),
        .H_NUM           ( H_NUM           ),
        .V_NUM           ( V_NUM           ),
        .DQ_WIDTH        ( 32              ),
        .LEN_WIDTH       ( 32              ),
        .PIX_WIDTH       ( 16              ),
        .LINE_ADDR_WIDTH ( 22              ),
        .FRAME_CNT_WIDTH ( CTRL_ADDR_WIDTH - 22 )
    ) dut_A (
        .ddr_clk       ( ddr_clk    ),
        .ddr_rstn      ( ddr_rstn   ),
        .wr_clk        ( wr_clk     ),
        .wr_fsync      ( fsync_A    ),
        .wr_en         ( en_A       ),
        .wr_data       ( data_A     ),
        .rd_bac        ( 1'b0       ),
        .ddr_wreq      ( wreq_A     ),
        .ddr_waddr     ( waddr_A    ),
        .ddr_wr_len    ( wlen_A     ),
        .ddr_wrdy      ( 1'b1       ),
        .ddr_wdone     ( wdone_A    ),
        .ddr_wdata     ( wdata_A    ),
        .ddr_wdata_req ( wdata_req_A ),
        .frame_wcnt    (            ),
        .frame_wirq    (            )
    );

    wr_buf #(
        .ADDR_WIDTH      ( CTRL_ADDR_WIDTH ),
        .ADDR_OFFSET     ( 32'd0           ),
        .H_NUM           ( H_NUM           ),
        .V_NUM           ( V_NUM           ),
        .DQ_WIDTH        ( 32              ),
        .LEN_WIDTH       ( 32              ),
        .PIX_WIDTH       ( 16              ),
        .LINE_ADDR_WIDTH ( 22              ),
        .FRAME_CNT_WIDTH ( CTRL_ADDR_WIDTH - 22 )
    ) dut_B (
        .ddr_clk       ( ddr_clk    ),
        .ddr_rstn      ( ddr_rstn   ),
        .wr_clk        ( wr_clk     ),
        .wr_fsync      ( fsync_B    ),
        .wr_en         ( en_B       ),
        .wr_data       ( data_B     ),
        .rd_bac        ( 1'b0       ),
        .ddr_wreq      ( wreq_B     ),
        .ddr_waddr     ( waddr_B    ),
        .ddr_wr_len    ( wlen_B     ),
        .ddr_wrdy      ( 1'b1       ),
        .ddr_wdone     ( wdone_B    ),
        .ddr_wdata     ( wdata_B    ),
        .ddr_wdata_req ( wdata_req_B ),
        .frame_wcnt    (            ),
        .frame_wirq    (            )
    );

    // probe x_cnt peaks (hierarchical ref, iverilog OK)
    always @(posedge wr_clk) begin
        if (dut_A.x_cnt > xcnt_max_A) xcnt_max_A = dut_A.x_cnt;
        if (dut_B.x_cnt > xcnt_max_B) xcnt_max_B = dut_B.x_cnt;
    end

    // ---- stimulus: identical frames, different wr_en shape ----
    integer f, l, i;
    initial begin
        repeat (20) @(posedge ddr_clk);
        ddr_rstn = 1;
        repeat (20) @(posedge ddr_clk);

        for (f = 0; f < FRAMES; f = f + 1) begin
            // frame sync: 40-cycle high pulse (vsync blanking), both DUTs
            fsync_A = 1; fsync_B = 1;
            repeat (40) @(posedge wr_clk);
            fsync_A = 0; fsync_B = 0;
            repeat (60) @(posedge wr_clk);

            for (l = 0; l < LINES_PER_FRAME; l = l + 1) begin
                // CASE A: camera-style strobe -- 1280 pulses, 50% duty
                // (pixel assembled every 2nd pclk, vld = cnt_h[0])
                for (i = 0; i < 2*H_NUM; i = i + 2) begin
                    en_A = 1; data_A = data_A + 1'b1;
                    @(posedge wr_clk);
                    en_A = 0;
                    @(posedge wr_clk);
                end
                // CASE B: envelope -- wr_en high continuously 1280 cycles
                en_B = 1; data_B = data_B + 1'b1;
                repeat (H_NUM) @(posedge wr_clk);
                en_B = 0;

                // inter-line gap (href low) -- both cases
                repeat (LINE_GAP) @(posedge wr_clk);
            end
        end
        repeat (200) @(posedge ddr_clk);

        $display("=====================================================");
        $display(" x_cnt max     : A(strobe)=%0d  B(envelope)=%0d (rd_pulse needs >%0d)",
                 xcnt_max_A, xcnt_max_B, H_NUM - 20);
        $display(" ddr_wreq count: A(strobe)=%0d  B(envelope)=%0d (expect 0 vs %0d)",
                 wreq_cnt_A, wreq_cnt_B, FRAMES * LINES_PER_FRAME);
        $display(" ddr_wdone     : A=%0d  B=%0d", wdone_cnt_A, wdone_cnt_B);
        if (wreq_cnt_A == 0 && wreq_cnt_B >= (FRAMES * LINES_PER_FRAME * 9) / 10)
            $display(" RESULT: PASS -- strobe produces ZERO DDR traffic, envelope drains every line");
        else
            $display(" RESULT: FAIL -- hypothesis not confirmed (A=%0d B=%0d)",
                     wreq_cnt_A, wreq_cnt_B);
        $display("=====================================================");
        $finish;
    end

    initial begin
        #50_000_000;
        $display("RESULT: FAIL -- timeout");
        $finish;
    end
endmodule
