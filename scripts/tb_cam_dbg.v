`timescale 1ns/1ps
// Smoke test: cam_dbg emits a decodable status line over uart_tx.
module tb_cam_dbg;
    reg kc = 0, ks = 0, rc = 0, rs = 0;
    always #4    kc = ~kc;     // "core" ~125MHz-ish
    always #18.5 ks = ~ks;     // 27MHz
    reg cam = 0, disp = 0, aw = 0, ar = 0, de = 0;
  reg cam2 = 0;
  always #19 cam2 = ~cam2;  // ~26MHz stand-in
  reg [24:0] pxc = 0;
  always @(posedge ks) pxc <= pxc + 1'd1;   // ~27M counts
    wire txd;

    cam_dbg #(.TICK_W(16)) u (
        .clk_core(kc), .rst_core(rc), .cam_frm(cam), .disp_frm(disp),
        .cam_de(de), .cam_init(1'b1), .cam_href(de), .cam_de16(de), .aw_hs(aw), .ar_hs(ar),
            .pix_cnt(pxc), .short_cnt(25'd0), .cam_pclk(cam2), .clk_sys(ks), .rst_sysn(rs), .txd(txd)
    );

    // stimulus: cam frame every 300 core cycles, disp every 150,
    // aw every 2nd cycle, ar every 4th (only ratios matter)
    integer c = 0;
    always @(posedge kc) if (rc) begin
        c <= c + 1;
        if (c == 300) c <= 0;
        cam  <= (c == 300);
        disp <= (c == 150);
        aw   <= (c % 2 == 0);
        de   <= (c % 500 < 40);
        ar   <= (c % 4 == 0);
    end

    initial begin
        repeat (10) @(posedge ks);
        rs = 1; rc = 1;
        repeat (3_000_000) @(posedge ks);
        $display("[TB] timeout waiting for line");
        $finish;
    end

    // idle-guarded UART frame decoder on txd
    localparam real BIT_NS = 234 * 37.0;   // bit time = 234 sys cycles @37ns
    reg [7:0] bytev;
    integer   bi;
    reg       dec_busy = 0;
    always @(negedge txd) if (rs && !dec_busy) begin
        dec_busy = 1;
        #(BIT_NS * 1.5);
        for (bi = 0; bi < 8; bi = bi + 1) begin
            bytev[bi] = txd;
            #BIT_NS;
        end
        #BIT_NS;   // stop
        if (bytev == 8'h0A) $write("\n");
        else $write("%c", bytev);
        dec_busy = 0;
    end
endmodule
