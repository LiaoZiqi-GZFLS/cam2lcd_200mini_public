`timescale 1ns / 1ps
// tb_wb_phase v2: ring fetch PHASE + DATA CONTENT check (A/B vs RAM latency).
//   bookkeeping: req-rise +1, beat +1, next trig -1 (gated by line_flag).
//   old bug: line_flag reset 0 -> first trig skipped -1 -> addr phase +1.
//   NEW check (board said -16px despite addr phase 0): the burst DATA must
//   start with the line's own first word. The first beat muxes rd_wdata_1d;
//   with a SYNC-read RAM (real BRAM, latency 1) that register may hold a
//   STALE/offset unit -> displayed line = [prev-line tail 16px][px..].
// Verdict A (async stub, latency 0) and B (sync stub, latency 1) each report:
//   beat0 low32 == shadow[first word of line]  and
//   beat63 low32 == shadow[word 504 of line]
module tb_wb_phase;
    reg wr_clk = 0;  always #5  wr_clk = ~wr_clk;   // 100MHz
    reg ddr_clk = 0; always #4  ddr_clk = ~ddr_clk; // 125MHz
    reg rstn = 0;

    reg        wr_fsync = 0;
    reg        wr_en = 0;
    reg [15:0] wr_data = 0;

    wire        ddr_wreq;
    wire [26:0] ddr_waddr;
    wire [31:0] ddr_wr_len;
    wire        ddr_wdone;
    wire [255:0] ddr_wdata;
    wire        ddr_wdata_req;

    localparam H_NUM = 1024;
    localparam BEATS = 64;          // 1024px * 16b / 256b
    localparam LINES_PER_FRAME = 4;

    wr_buf #(
        .ADDR_WIDTH(27), .H_NUM(H_NUM), .V_NUM(LINES_PER_FRAME),
        .DQ_WIDTH(32), .LEN_WIDTH(32), .PIX_WIDTH(16),
        .LINE_ADDR_WIDTH(22), .FRAME_CNT_WIDTH(5)
    ) dut (
        .ddr_clk(ddr_clk), .ddr_rstn(rstn),
        .wr_clk(wr_clk), .wr_fsync(wr_fsync), .wr_en(wr_en), .wr_data(wr_data),
        .rd_bac(1'b0),
        .ddr_wreq(ddr_wreq), .ddr_waddr(ddr_waddr), .ddr_wr_len(ddr_wr_len),
        .ddr_wrdy(1'b1), .ddr_wdone(ddr_wdone),
        .ddr_wdata(ddr_wdata), .ddr_wdata_req(ddr_wdata_req),
        .frame_wcnt(), .frame_wirq()
    );

    // expected first/last words of each line, captured AT WRITE TIME
    // (shared shadow would be overwritten by later frames -> invalid)
    reg [31:0] exp0 [0:63];
    reg [31:0] expN [0:63];
    reg [9:0]  wcnt = 0;          // words written in current line
    reg        wr_en_d = 0;
    integer    nline = 0;
    always @(posedge wr_clk) begin
        wr_en_d <= wr_en;
        if (wr_en && !wr_en_d) wcnt <= 10'd0;        // line rise (write_en lags)
        else if (dut.write_en) begin
            if (wcnt == 10'd0)    exp0[nline % 64] <= dut.write_data;
            if (wcnt == 10'd504)  expN[nline % 64] <= dut.write_data;
            wcnt <= wcnt + 10'd1;
        end
        if (!wr_en && wr_en_d) nline = nline + 1;    // line fall -> next burst
    end

    // ---------------- mock DDR master ------------------------------------
    reg        req_d = 0;
    reg [6:0]  beat = 0;
    reg        busy = 0;
    reg [3:0]  start_dly = 0;      // real wr_cmd_trans: cmd->AXI->beats >=8 clks
    reg [31:0] b0_data [0:63];
    reg [31:0] bN_data [0:63];      // beat63 low32 (word base+504)
    integer    nburst = 0;
    assign ddr_wdata_req = busy;
    assign ddr_wdone = (beat == BEATS);

    always @(posedge ddr_clk) begin
        req_d <= ddr_wreq;
        if (!rstn) begin busy <= 0; beat <= 0; end
        else if (!busy && ddr_wreq && !req_d) start_dly <= 4'd1;      // rise seen
        else if (!busy && start_dly != 0) begin
            if (start_dly == 4'd8) begin busy <= 1; beat <= 0; start_dly <= 0; end
            else start_dly <= start_dly + 4'd1;
        end else if (busy) begin
            if (beat == 0)          b0_data[nburst % 64] <= ddr_wdata[31:0];
            if (beat == BEATS - 1)  bN_data[nburst % 64] <= ddr_wdata[31:0];
            if (beat == BEATS - 1) begin busy <= 0; nburst = nburst + 1; end
            beat <= beat + 1;
        end
    end

    // ---------------- drive camera-like frames --------------------------------
    integer f, l, i;
    initial begin
        rstn = 0;
        repeat (20) @(posedge wr_clk);
        rstn = 1;
        repeat (20) @(posedge wr_clk);

        for (f = 0; f < 3; f = f + 1) begin
            @(posedge wr_clk); #1; wr_fsync = 1;
            @(posedge wr_clk); #1; wr_fsync = 0;
            repeat (50) @(posedge wr_clk);
            for (l = 0; l < LINES_PER_FRAME; l = l + 1) begin
                @(posedge wr_clk); #1; wr_en = 1;
                for (i = 0; i < H_NUM; i = i + 1) begin
                    wr_data = wr_data + 1'b1;
                    @(posedge wr_clk);
                end
                @(posedge wr_clk); #1; wr_en = 0;
                repeat (30) @(posedge wr_clk);
            end
            repeat (400) @(posedge wr_clk);
        end
        repeat (100) @(posedge wr_clk);

        // ---- verdict: burst DATA must be the line's own words ----
        begin : verdict
            integer bad, b, base;
            bad = 0;
            for (b = 0; b < nburst; b = b + 1) begin
                if (b0_data[b % 64] !== exp0[b % 64]) begin
                    bad = bad + 1;
                    $display("burst%0d beat0 got=%h exp=%h", b,
                             b0_data[b % 64], exp0[b % 64]);
                end
                if (bN_data[b % 64] !== expN[b % 64]) begin
                    bad = bad + 1;
                    $display("burst%0d beat63 got=%h exp=%h", b,
                             bN_data[b % 64], expN[b % 64]);
                end
            end
            $display("bursts=%0d content-mismatch=%0d", nburst, bad);
            if (bad == 0)
                $display("RESULT: PASS -- burst content aligned with written line");
            else
                $display("RESULT: FAIL (%0d content errors)", bad);
        end
        $finish;
    end

    initial begin
        #4_000_000;
        $display("RESULT: FAIL -- timeout");
        $finish;
    end
endmodule
