`timescale 1ns/1ps
// 5:4 nearest-neighbour downscaler, RGB565: 1280x720 -> 1024x576.
//
// Keeps input pixel x where x%5 != 4 and input line y where y%5 != 4, so
// output pixel/line k maps to input floor(5k/4) = k + k/4.
//
// wr_buf requires a CONTINUOUS OUT_W-pixel envelope per line (its x_cnt counts
// consecutive wr_en cycles). The kept pixels arrive 4-of-5, so they are
// collected in a two-bank line buffer and replayed at 1 px/clk while the next
// input line is captured. Output line k is therefore streamed during input
// line k+1 (plus the dropped-line gaps of the 5:4 vertical pattern).
//
// Bank alternation guarantees the replay never reads the bank being written:
// no read-during-write hazard, and a plain registered-write/async-read array
// (distributed RAM) is sufficient -- no block-RAM inference.
module video_scale_nn #(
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
    // OUT_W is fixed at 1024: AW=10 per bank, 11-bit address selects the bank.
    localparam AW = 10;

    reg [15:0] mem [0:(2<<AW)-1];

    reg        de_d;
    reg [2:0]  h_ph;        // input x modulo 5
    reg [2:0]  v_ph;        // input line modulo 5
    reg [AW:0] wr_x;        // kept-pixel index of the NEXT pixel to write
    reg        wr_bank;
    reg        line_ready;  // a completed kept line waits in bank ~wr_bank
    reg        pop_active;
    reg        pop_bank;
    reg [AW:0] pop_idx;
    reg [AW:0] pop_cnt;
    reg [15:0] rd_data;

    wire             line_start = de_in && !de_d;
    wire             keep_px    = de_in && (h_ph != 3'd4);
    wire [AW:0]      wr_idx     = line_start ? {(AW+1){1'b0}} : wr_x;
    wire [AW:0]      wr_addr    = {wr_bank, wr_idx[AW-1:0]};
    wire [AW:0]      rd_addr    = {pop_bank, pop_idx[AW-1:0]};

    always @(posedge clk) begin
        if (keep_px) mem[wr_addr] <= pix_in;
        rd_data <= mem[rd_addr];       // registered read: maps to one block RAM
    end

    always @(posedge clk) begin
        if (!rst_n || frame_rst) begin
            de_d <= 1'b0; de_out <= 1'b0; pix_out <= 16'd0;
            h_ph <= 3'd0; v_ph <= 3'd0; wr_x <= {(AW+1){1'b0}};
            wr_bank <= 1'b0; line_ready <= 1'b0;
            pop_active <= 1'b0; pop_bank <= 1'b0; pop_idx <= {(AW+1){1'b0}};
            pop_cnt <= {(AW+1){1'b0}};
        end else begin
            de_d <= de_in;
            de_out <= 1'b0;

            // ---- input side: keep 4 of every 5 pixels / lines -------------
            if (de_in) begin
                if (line_start) begin
                    h_ph <= 3'd1;
                    wr_x <= {(AW+1){1'b0}};
                end else begin
                    h_ph <= (h_ph == 3'd4) ? 3'd0 : h_ph + 3'd1;
                end
                if (keep_px) wr_x <= wr_idx + 1'b1;
            end else if (de_d) begin
                // line end: publish the kept line, retire its bank
                if (v_ph != 3'd4) begin
                    line_ready <= 1'b1;
                    wr_bank    <= ~wr_bank;
                end
                v_ph <= (v_ph == 3'd4) ? 3'd0 : v_ph + 3'd1;
                h_ph <= 3'd0;
            end

            // ---- output side: replay one line per input line ---------------
            // rd_data has one cycle of RAM latency: cycle 0 after the pop
            // start primes the read, then 1024 consecutive output cycles.
            if (pop_active) begin
                if (pop_cnt != {(AW+1){1'b0}}) begin
                    de_out  <= 1'b1;
                    pix_out <= rd_data;
                end
                if (pop_cnt == OUT_W) begin
                    pop_active <= 1'b0;
                end else begin
                    pop_cnt <= pop_cnt + 1'b1;
                    pop_idx <= pop_idx + 1'b1;
                end
            end else if (line_start && line_ready) begin
                // next line starts: the completed line sits in ~wr_bank
                pop_active <= 1'b1;
                pop_bank   <= ~wr_bank;
                pop_idx    <= {(AW+1){1'b0}};
                pop_cnt    <= {(AW+1){1'b0}};
                line_ready <= 1'b0;
            end
        end
    end
endmodule
