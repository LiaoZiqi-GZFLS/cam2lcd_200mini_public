`timescale 1ns / 1ps
// tb_wr_rollback: verifies the exact-length line discipline added to wr_buf:
//   line1 full (1024px)  -> 1 drain, wr_addr = 512
//   line2 short (900px)  -> NO drain (short line discarded), wr_addr rolled back to 512
//   line3 full (1024px)  -> 2nd drain, wr_addr = 1024
// Prior bug: a 1005..1023px short line drained a half-filled buffer AND left
// wr_addr mid-line -> every later line shifted (screen jitter + color shift).
module tb_wr_rollback;
    localparam H_NUM = 1024;

    reg wr_clk = 0, ddr_clk = 0;
    always #10 wr_clk = ~wr_clk;
    always #5  ddr_clk = ~ddr_clk;

    reg  rst = 0;
    reg  fsync = 0, wr_en = 0;
    reg  [15:0] wr_data = 0;

    wire wreq;
    wire [27:0] waddr;
    wire [31:0] wlen;
    wire [255:0] wdata_w;
    reg  wdata_req = 0, wdone = 0;
    reg  [3:0] st = 0;
    always @(posedge ddr_clk) begin
        if (!rst) begin st <= 0; wdata_req <= 0; wdone <= 0; end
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

    integer wdone_cnt = 0;
    always @(posedge ddr_clk) if (rst && wdone) wdone_cnt = wdone_cnt + 1;

    wr_buf #(
        .ADDR_WIDTH(28), .ADDR_OFFSET(32'd0), .H_NUM(H_NUM), .V_NUM(720),
        .DQ_WIDTH(32), .LEN_WIDTH(32), .PIX_WIDTH(16),
        .LINE_ADDR_WIDTH(22), .FRAME_CNT_WIDTH(6)
    ) dut (
        .ddr_clk(ddr_clk), .ddr_rstn(rst), .wr_clk(wr_clk),
        .wr_fsync(fsync), .wr_en(wr_en), .wr_data(wr_data),
        .rd_bac(1'b0),
        .ddr_wreq(wreq), .ddr_waddr(waddr), .ddr_wr_len(wlen),
        .ddr_wrdy(1'b1), .ddr_wdone(wdone),
        .ddr_wdata(wdata_w), .ddr_wdata_req(wdata_req),
        .frame_wcnt(), .frame_wirq()
    );

    task full_line;
        integer i;
        begin
            for (i = 0; i < H_NUM; i = i + 1) begin
                wr_en = 1; wr_data = wr_data + 1'b1;
                @(posedge wr_clk);
            end
            wr_en = 0;
            repeat (200) @(posedge wr_clk);   // hblank incl. drain latency
        end
    endtask

    task short_line(input integer n);
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) begin
                wr_en = 1; wr_data = wr_data + 1'b1;
                @(posedge wr_clk);
            end
            wr_en = 0;
            repeat (200) @(posedge wr_clk);
        end
    endtask

    integer errs = 0;
    initial begin
        repeat (10) @(posedge wr_clk);
        rst = 1;
        // ddr_rstn must be SYNCED into wr domain (>=2 wr_clk) BEFORE the
        // fsync rising edge, else wr_enable never arms (arm gate needs both)
        repeat (5) @(posedge wr_clk);
        // arm wr_enable
        fsync = 1; repeat (10) @(posedge wr_clk);
        fsync = 0; repeat (50) @(posedge wr_clk);

        full_line;
        $display("DBG wr_enable=%b x_cnt=%0d ddr2d=%b fsync_1d=%b wr_rst=%b line_base=%0d",
                 dut.wr_enable, dut.x_cnt, dut.ddr_rstn_2d, dut.wr_fsync_1d, dut.wr_rst, dut.line_base);
        if (wdone_cnt != 1) begin $display("FAIL: after line1 drain=%0d", wdone_cnt); errs=errs+1; end
        if (dut.wr_addr !== 12'd512) begin $display("FAIL: after line1 wr_addr=%0d (want 512)", dut.wr_addr); errs=errs+1; end

        short_line(900);
        if (wdone_cnt != 1) begin $display("FAIL: short line must NOT drain, drain=%0d", wdone_cnt); errs=errs+1; end
        if (dut.wr_addr !== 12'd512) begin $display("FAIL: short line must roll back wr_addr=%0d (want 512)", dut.wr_addr); errs=errs+1; end

        full_line;
        if (wdone_cnt != 2) begin $display("FAIL: after line3 drain=%0d (want 2)", wdone_cnt); errs=errs+1; end
        if (dut.wr_addr !== 12'd1024) begin $display("FAIL: after line3 wr_addr=%0d (want 1024)", dut.wr_addr); errs=errs+1; end

        if (errs == 0)
            $display("RESULT: PASS -- full lines drain exactly, short line discarded with wr_addr rollback");
        else
            $display("RESULT: FAIL (%0d errors)", errs);
        $finish;
    end

    initial begin
        #5_000_000;
        $display("RESULT: FAIL -- timeout");
        $finish;
    end
endmodule
