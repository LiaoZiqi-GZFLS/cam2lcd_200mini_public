`timescale 1ns/1ps
// 5:4 bilinear downscaler, RGB565 in/out.
// Input : 1280 px per line, continuous de_in envelope, pixel_clk.
// Output: 1024 px per line, continuous de_out envelope, 576 lines per frame.
module video_scale_bilinear #(
    parameter IN_W  = 1280,
    parameter IN_H  = 720,
    parameter OUT_W = 1024,
    parameter OUT_H = 576
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        frame_rst,
    input  wire        de_in,
    input  wire [15:0] pix_in,
    output reg         de_out,
    output reg  [15:0] pix_out
);
    reg [15:0] lb0 [0:OUT_W-1];
    reg [15:0] lb1 [0:OUT_W-1];
    reg [15:0] lb2 [0:OUT_W-1];

    function [7:0] e5(input [4:0] v); e5 = {v, v[4:2]}; endfunction
    function [7:0] e6(input [5:0] v); e6 = {v, v[5:4]}; endfunction
    function [7:0] bl(input [7:0] a, input [7:0] b, input [1:0] w);
        bl = (a * (4 - w) + b * w + 2) >> 2;
    endfunction
    function [15:0] bp(input [15:0] a, input [15:0] b, input [1:0] w);
        reg [7:0] r, g, bb;
        begin
            r  = bl(e5(a[15:11]), e5(b[15:11]), w);
            g  = bl(e6(a[10:5]),  e6(b[10:5]),  w);
            bb = bl(e5(a[4:0]),   e5(b[4:0]),   w);
            bp = {r[7:3], g[7:2], bb[7:3]};
        end
    endfunction

    reg        de_d;
    reg [10:0] in_x;
    reg [9:0]  in_line;
    reg [15:0] prev_pix;
    reg [15:0] h_pos;
    reg [10:0] h_x;
    reg [1:0]  wr_sel, prev_sel;

    reg        done;
    reg [9:0]  done_line;
    reg [1:0]  done_cur, done_prev;

    reg [15:0] v_pos;
    reg [9:0]  out_line;

    wire [15:0] h_x1 = (h_pos + 16'd3) >> 2;
    wire [15:0] h_x0 = h_pos >> 2;
    wire [1:0]  h_w  = h_pos[1:0];
    wire        h_go = de_in && (h_x < OUT_W) && (h_x1 == {5'd0, in_x});
    wire [15:0] h_src0 = (h_x0 == {5'd0, in_x}) ? pix_in : prev_pix;
    wire [15:0] h_pix  = bp(h_src0, pix_in, h_w);

    wire [15:0] v_y1 = (v_pos + 16'd3) >> 2;
    wire [1:0]  v_w  = v_pos[1:0];

    // horizontal pass (write buffer wr_sel)
    always @(posedge clk) begin
        if (!rst_n) begin
            de_d <= 0; in_x <= 0; in_line <= 0; prev_pix <= 0;
            h_pos <= 0; h_x <= 0; wr_sel <= 0; prev_sel <= 0;
            done <= 0; done_line <= 0; done_cur <= 0; done_prev <= 0;
        end else if (frame_rst) begin
            de_d <= 0; in_x <= 0; in_line <= 0; prev_pix <= 0;
            h_pos <= 0; h_x <= 0; wr_sel <= 0; prev_sel <= 0;
            done <= 0; done_line <= 0; done_cur <= 0; done_prev <= 0;
        end else begin
            de_d <= de_in;
            done <= 1'b0;
            if (de_in) begin
                if (!de_d) begin
                    // first pixel of a line: out0 = src0
                    in_x <= 11'd1;
                    prev_pix <= pix_in;
                    h_pos <= 16'd5;
                    h_x <= 11'd1;
                    case (wr_sel)
                        2'd0: lb0[0] <= pix_in;
                        2'd1: lb1[0] <= pix_in;
                        2'd2: lb2[0] <= pix_in;
                    endcase
                end else begin
                    prev_pix <= pix_in;
                    in_x <= in_x + 11'd1;
                    if (h_go) begin
                        case (wr_sel)
                            2'd0: lb0[h_x[9:0]] <= h_pix;
                            2'd1: lb1[h_x[9:0]] <= h_pix;
                            2'd2: lb2[h_x[9:0]] <= h_pix;
                        endcase
                        h_x <= h_x + 11'd1;
                        h_pos <= h_pos + 16'd5;
                    end
                    if (in_x == IN_W-1) begin
                        done <= 1'b1;
                        done_line <= in_line;
                        done_cur <= wr_sel;
                        done_prev <= prev_sel;
                        prev_sel <= wr_sel;
                        wr_sel <= (wr_sel == 2'd2) ? 2'd0 : wr_sel + 2'd1;
                        in_line <= (in_line == IN_H-1) ? 10'd0 : in_line + 1;
                    end
                end
            end
        end
    end

    // vertical pass + output streaming
    reg [1:0]  ost;       // 0 idle, 1 read[0], 2 run, 3 last
    reg [9:0]  ox;
    reg [1:0]  oa, ob, ow;
    reg [15:0] ra, rb;

    always @(posedge clk) begin
        if (!rst_n || frame_rst) begin
            ost <= 0; ox <= 0; oa <= 0; ob <= 0; ow <= 0;
            ra <= 0; rb <= 0; de_out <= 0; pix_out <= 0;
            v_pos <= 0; out_line <= 0;
        end else begin
            de_out <= 1'b0;
            case (ost)
                2'd0: begin
                    if (done && (v_y1 == {6'd0, done_line}) && (out_line < OUT_H)) begin
                        oa <= (v_w == 2'd0) ? done_cur : done_prev;
                        ob <= done_cur;
                        ow <= v_w;
                        ox <= 10'd0;
                        ost <= 2'd1;
                        v_pos <= v_pos + 16'd5;
                    end
                end
                2'd1: begin
                    case (oa)
                        2'd0: ra <= lb0[0];
                        2'd1: ra <= lb1[0];
                        2'd2: ra <= lb2[0];
                    endcase
                    case (ob)
                        2'd0: rb <= lb0[0];
                        2'd1: rb <= lb1[0];
                        2'd2: rb <= lb2[0];
                    endcase
                    ox <= 10'd1;
                    ost <= 2'd2;
                end
                2'd2: begin
                    case (oa)
                        2'd0: ra <= lb0[ox];
                        2'd1: ra <= lb1[ox];
                        2'd2: ra <= lb2[ox];
                    endcase
                    case (ob)
                        2'd0: rb <= lb0[ox];
                        2'd1: rb <= lb1[ox];
                        2'd2: rb <= lb2[ox];
                    endcase
                    pix_out <= bp(ra, rb, ow);
                    de_out <= 1'b1;
                    if (ox == OUT_W-1) ost <= 2'd3;
                    else ox <= ox + 10'd1;
                end
                2'd3: begin
                    pix_out <= bp(ra, rb, ow);
                    de_out <= 1'b1;
                    out_line <= out_line + 10'd1;
                    ost <= 2'd0;
                end
            endcase
        end
    end
endmodule
