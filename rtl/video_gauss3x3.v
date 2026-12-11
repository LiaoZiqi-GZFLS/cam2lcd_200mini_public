`timescale 1ns/1ps
// 3x3 Gaussian denoiser, RGB565 in / RGB888 out, kernel [1 2 1; 2 4 2; 1 2 1]/16.
// Display domain: W active pixels per line, LINE_COUNT active lines per frame,
// continuous de_in / de_out envelopes, pixel_clk.
//
// The line buffers hold the sensor-native RGB565 (16 bits). PDS 2025.2 maps
// inferred distributed RAM at most 16 bits wide (a 1024x24 array comes back as
// 1024x16, losing 8 bits => washed-out image), so buffering 888 would be
// silently truncated. RGB565 is exactly 16 bits and carries all the sensor
// information; each line read is expanded to RGB888 by bit replication before
// the convolution.
//
// Output row n-1 is streamed during input row n, one pixel behind (the window
// needs the right neighbour), i.e. one line + one pixel of latency. Edges are
// replicated: the first output row repeats row 0 as its top tap, and after the
// last input line the design replays it as a "flush" line so every frame emits
// exactly W*LINE_COUNT pixels (last row uses row LINE_COUNT-2 / row LINE_COUNT-1
// with the bottom tap replicated).
//
// flush_start : one-cycle pix_clk pulse from the top at the FIRST active cycle
//            of the panel line that must carry the flush row (row 587 with the
//            11..586 prefetch window). After the last of LINE_COUNT input lines
//            the design parks in S_WAIT with flush_pending=1 and holds de_out
//            low; only when flush_start arrives does it stream the flush row.
//            Without this handshake the flush starts inside the H front porch
//            right after the last input line and the last image row straddles
//            two panel lines.
//
// enable=0 : identical line/pixel timing, the filter result is replaced by the
//            delayed centre pixel, so toggling never shifts the raster; the
//            flush row still waits for flush_start.
// frame_rst : clears the line counter, the wait state and the buffer ring,
//            waits for the next frame.
module video_gauss3x3 #(
    parameter W          = 1024,
    parameter LINE_COUNT = 576,
    parameter PIX_W      = 24
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire              frame_rst,  // display vsync / frame start
    input  wire              flush_start,// top: 1-cycle pulse at the flush line's first active pixel
    input  wire              de_in,
    input  wire [15:0]       pix_in,     // RGB565 (sensor native)
    input  wire              enable,     // 1 = filtered, 0 = delayed bypass
    output reg               de_out,
    output reg  [PIX_W-1:0]  pix_out     // RGB888
);
    localparam S_LINE  = 3'd0; // streaming an input line
    localparam S_TAIL  = 3'd1; // one extra cycle: rightmost output pixel of the row
    localparam S_WAIT  = 3'd5; // last input line done, parked until flush_start
    localparam S_FLUSH = 3'd2; // replaying the last input line as the last output row
    localparam S_FTAIL = 3'd3; // flush counterpart of S_TAIL
    localparam S_DONE  = 3'd4; // frame finished, wait for frame_rst

    // 16-bit line buffers (RGB565): exactly PDS's distributed-RAM width cap.
    reg [15:0] lb0 [0:W-1];
    reg [15:0] lb1 [0:W-1];
    reg [15:0] lb2 [0:W-1];

    // Explicit per-channel convolution.  (An earlier version selected the
    // channel with ch(p,s) inside a case; PDS 2025.2 emitted "case item never
    // match" warnings and mapped the 1024x24 line buffers as 1024x16 with
    // dangling low bits, so the channel selection is now hard-wired.)
    reg        de_d;
    reg [2:0]  st;
    reg        flush_pending; // last input line done, flush row not yet released
    reg [10:0] in_x;
    reg [10:0] fx;
    reg [10:0] in_line;
    reg [1:0]  wr_sel, a_sel, b_sel;

    // A = row n-2, B = row n-1, C = current input row (row n)
    reg [PIX_W-1:0] a_d1, a_d2; // A[x-1], A[x-2]
    reg [PIX_W-1:0] b_d1, b_d2; // B[x-1], B[x-2]
    reg [PIX_W-1:0] c_d1, c_d2; // C[x-1], C[x-2]

    wire [10:0] rd_x  = (in_x < W) ? in_x : W-1;
    wire [10:0] frd_x = (fx   < W) ? fx   : W-1;
    wire [10:0] adr   = (st == S_FLUSH) ? frd_x : rd_x;

    wire [15:0] a_raw = (a_sel == 2'd0) ? lb0[adr] :
                        (a_sel == 2'd1) ? lb1[adr] : lb2[adr];
    wire [15:0] b_raw = (b_sel == 2'd0) ? lb0[adr] :
                        (b_sel == 2'd1) ? lb1[adr] : lb2[adr];
    // RGB565 -> RGB888 by bit replication, written out explicitly (no
    // Verilog function: PDS's function inlining has been unreliable).
    wire [PIX_W-1:0] a_rd = {a_raw[15:11], a_raw[15:13],
                             a_raw[10:5],  a_raw[10:9],
                             a_raw[4:0],   a_raw[4:2]};
    wire [PIX_W-1:0] b_rd = {b_raw[15:11], b_raw[15:13],
                             b_raw[10:5],  b_raw[10:9],
                             b_raw[4:0],   b_raw[4:2]};
    wire [PIX_W-1:0] c_in = {pix_in[15:11], pix_in[15:13],
                             pix_in[10:5],  pix_in[10:9],
                             pix_in[4:0],   pix_in[4:2]};

    // flush replays the last line: the C row is read back from the B buffer
    wire flush = (st == S_FLUSH) || (st == S_FTAIL);
    wire [PIX_W-1:0] c_rd = flush ? b_rd : c_in;

    // one-cycle tail: rightmost tap replicated
    wire tail = (st == S_TAIL) || (st == S_FTAIL);
    wire [PIX_W-1:0] w00 = a_d2, w01 = a_d1, w02 = tail ? a_d1 : a_rd;
    wire [PIX_W-1:0] w10 = b_d2, w11 = b_d1, w12 = tail ? b_d1 : b_rd;
    wire [PIX_W-1:0] w20 = c_d2, w21 = c_d1, w22 = tail ? c_d1 : c_rd;

    // (sum + 8) >> 4, saturated to 0..255.  Plain combinational wires:
    // PDS 2025.2 mis-inlined the previous multi-argument functions on
    // hardware, so no functions/case statements are used here.
    wire [15:0] sum_r =
          w00[23:16] + {w01[23:16], 1'b0} + w02[23:16]
        + {w10[23:16], 1'b0} + {w11[23:16], 2'b00} + {w12[23:16], 1'b0}
        + w20[23:16] + {w21[23:16], 1'b0} + w22[23:16] + 16'd8;
    wire [15:0] sum_g =
          w00[15:8] + {w01[15:8], 1'b0} + w02[15:8]
        + {w10[15:8], 1'b0} + {w11[15:8], 2'b00} + {w12[15:8], 1'b0}
        + w20[15:8] + {w21[15:8], 1'b0} + w22[15:8] + 16'd8;
    wire [15:0] sum_b =
          w00[7:0] + {w01[7:0], 1'b0} + w02[7:0]
        + {w10[7:0], 1'b0} + {w11[7:0], 2'b00} + {w12[7:0], 1'b0}
        + w20[7:0] + {w21[7:0], 1'b0} + w22[7:0] + 16'd8;

    wire [15:0] q_r = sum_r >> 4;
    wire [15:0] q_g = sum_g >> 4;
    wire [15:0] q_b = sum_b >> 4;
    wire [7:0]  y_r = (q_r > 16'd255) ? 8'd255 : q_r[7:0];
    wire [7:0]  y_g = (q_g > 16'd255) ? 8'd255 : q_g[7:0];
    wire [7:0]  y_b = (q_b > 16'd255) ? 8'd255 : q_b[7:0];
    wire [PIX_W-1:0] gauss = {y_r, y_g, y_b};

    always @(posedge clk) begin
        if (!rst_n || frame_rst) begin
            de_d <= 1'b0; de_out <= 1'b0; pix_out <= {PIX_W{1'b0}};
            st <= S_LINE; in_x <= 11'd0; fx <= 11'd0; in_line <= 11'd0;
            flush_pending <= 1'b0;
            wr_sel <= 2'd0; a_sel <= 2'd1; b_sel <= 2'd2;
            a_d1 <= {PIX_W{1'b0}}; a_d2 <= {PIX_W{1'b0}};
            b_d1 <= {PIX_W{1'b0}}; b_d2 <= {PIX_W{1'b0}};
            c_d1 <= {PIX_W{1'b0}}; c_d2 <= {PIX_W{1'b0}};
        end else begin
            de_d <= de_in;
            case (st)
                // ---------------------------------------------- input line
                S_LINE: begin
                    if (de_in) begin
                        if (!de_d) begin
                            // first pixel: row buffer, window edge taps replicated
                            in_x <= 11'd1;
                            case (wr_sel)
                                2'd0: lb0[0] <= pix_in;
                                2'd1: lb1[0] <= pix_in;
                                2'd2: lb2[0] <= pix_in;
                            endcase
                            a_d1 <= a_rd; a_d2 <= a_rd;
                            b_d1 <= b_rd; b_d2 <= b_rd;
                            c_d1 <= c_in; c_d2 <= c_in;
                            de_out <= 1'b0;
                        end else begin
                            case (wr_sel)
                                2'd0: lb0[in_x] <= pix_in;
                                2'd1: lb1[in_x] <= pix_in;
                                2'd2: lb2[in_x] <= pix_in;
                            endcase
                            a_d2 <= a_d1; a_d1 <= a_rd;
                            b_d2 <= b_d1; b_d1 <= b_rd;
                            c_d2 <= c_d1; c_d1 <= c_in;
                            // output pixel x-1 of row n-1 (row 0 is the first row)
                            de_out  <= (in_line != 11'd0);
                            pix_out <= enable ? gauss : b_d1;
                            if (in_x == W-1) st <= S_TAIL;
                            else             in_x <= in_x + 11'd1;
                        end
                    end else begin
                        de_out <= 1'b0;
                    end
                end
                // ------------------------------------ rightmost pixel of a row
                S_TAIL: begin
                    de_out  <= (in_line != 11'd0);
                    pix_out <= enable ? gauss : b_d1;
                    if (in_line == 11'd0) begin
                        // top edge: row 0 is both A and B for output row 0
                        a_sel <= wr_sel;
                        b_sel <= wr_sel;
                    end else begin
                        a_sel <= b_sel;
                        b_sel <= wr_sel;
                    end
                    wr_sel  <= (wr_sel == 2'd2) ? 2'd0 : wr_sel + 2'd1;
                    in_line <= in_line + 11'd1;
                    if (in_line == LINE_COUNT-1) begin
                        // last row: replay it, bottom tap replicated -- but only
                        // once the top says the panel line is open (flush_start)
                        st <= S_WAIT;
                        flush_pending <= 1'b1;
                        fx <= 11'd0;
                    end else begin
                        st <= S_LINE;
                        in_x <= 11'd0;
                    end
                end
                // ------------------------- wait for the flush row's time slot
                // The last input line is complete and buffered; hold de_out low
                // so the flush row does not start inside this line's H front
                // porch. flush_start (first active pixel of panel row 587) then
                // releases the flush, landing the whole row in one active window.
                S_WAIT: begin
                    de_out <= 1'b0;
                    if (flush_pending && flush_start) begin
                        flush_pending <= 1'b0;
                        fx <= 11'd0;
                        st <= S_FLUSH;
                    end
                end
                // ------------------------------------------- flush (last row)
                S_FLUSH: begin
                    de_out <= 1'b0;
                    if (fx == 11'd0) begin
                        a_d1 <= a_rd; a_d2 <= a_rd;
                        b_d1 <= b_rd; b_d2 <= b_rd;
                        c_d1 <= b_rd; c_d2 <= b_rd;
                        fx <= 11'd1;
                    end else begin
                        a_d2 <= a_d1; a_d1 <= a_rd;
                        b_d2 <= b_d1; b_d1 <= b_rd;
                        c_d2 <= c_d1; c_d1 <= b_rd;
                        de_out  <= 1'b1;
                        pix_out <= enable ? gauss : b_d1;
                        if (fx == W-1) st <= S_FTAIL;
                        else           fx <= fx + 11'd1;
                    end
                end
                S_FTAIL: begin
                    de_out  <= 1'b1;
                    pix_out <= enable ? gauss : b_d1;
                    st <= S_DONE;
                end
                default: begin // S_DONE: frame complete, wait for frame_rst
                    de_out <= 1'b0;
                end
            endcase
        end
    end
endmodule
