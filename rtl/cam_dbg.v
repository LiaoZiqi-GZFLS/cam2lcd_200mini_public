// cam_dbg v3: per-tick UART status line for cam2lcd bring-up.
//   "I=x X=xxxxxxx pL=xxxxxxx L=xxxx H=xxxx F=xxxx pF=xxxxxxx V=xx S=xxxxx G=xxxxx A=xxxxx R=xxxxx\r\n"
//   I    = camera SCCB config-done flag (level)
//   X    = pix_clk cycles elapsed per tick -> pix_hz = X / tick_secs (tick=2^25 core cyc)
//   pL   = last camera LINE period in core cycles (stable => sensor really streaming)
//   F/pF = camera vsync edge count / last gap (random gaps => vsync pin noisy)
//   V    = display vsync edges per tick (~2.6 => 10Hz, ~16 => 60.8Hz)
//   A/R  = AXI write/read burst deltas; active stream 1024x576: A/F=2304,
//          R/V=2304 healthy; SCALE_BYPASS=1 (1024x720): 2880/2400
module cam_dbg #(
    parameter TICK_W = 25
) (
    input  wire        clk_core,   // core_clk
    input  wire        rst_core,   // ddr_init_done
    input  wire        cam_frm,    // camera vsync level (2FF-sampled)
    input  wire        cam_de,     // line envelope of the WRITE stream (1024-px: scaled or cropped)
    input  wire        cam_init,   // SCCB cfg_done level
    input  wire        disp_frm,   // display vs level
    input  wire        aw_hs,
    input  wire        ar_hs,
    input  wire [24:0] pix_cnt,    // free-running pix_clk-domain counter (hb_cnt)
    input  wire [24:0] short_cnt,  // short-line counter; scaled stream (<1024px) in normal mode, raw crop in bypass
    input  wire        cam_pclk,    // camera pclk, sampled in core domain for dropout detection
    input  wire        cam_href,    // RAW camera href pin (sensor truth)
    input  wire        cam_de16,    // cmos_8_16bit rectified envelope (pre 1024-gate)
    input  wire        clk_sys,    // 27MHz
    input  wire        rst_sysn,
    output wire        txd
);
    // ---------------- core_clk domain ----------------
    reg [2:0] cf = 0, cl = 0, df = 0, ci = 0, chh = 0, cd16 = 0;
    always @(posedge clk_core or negedge rst_core)
        if (!rst_core) begin chh <= 0; cd16 <= 0; end
        else begin
            chh  <= {chh[1:0], cam_href};
            cd16 <= {cd16[1:0], cam_de16};
        end
    wire href_e = ~chh[2]  & chh[1];
    wire de16_e = ~cd16[2] & cd16[1];
    always @(posedge clk_core or negedge rst_core)
        if (!rst_core) begin cf <= 0; cl <= 0; df <= 0; ci <= 0; end
        else begin
            cf <= {cf[1:0], cam_frm};
            cl <= {cl[1:0], cam_de};
            df <= {df[1:0], disp_frm};
            ci <= {ci[1:0], cam_init};
        end
    wire cam_e  = ~cf[2] & cf[1];
    wire line_e = ~cl[2] & cl[1];
    wire disp_e = ~df[2] & df[1];

    reg [23:0] cF = 0, cV = 0, cA = 0, cR = 0;
    reg [15:0] cL = 0, cH = 0;
    always @(posedge clk_core or negedge rst_core)
        if (!rst_core) begin cF <= 0; cV <= 0; cA <= 0; cR <= 0; cL <= 0; cH <= 0; end
        else begin
            if (href_e) cH <= cH + 1'b1;
            if (de16_e) cL <= cL + 1'b1;
            if (cam_e)  cF <= cF + 1'b1;
            if (disp_e) cV <= cV + 1'b1;
            if (aw_hs)  cA <= cA + 1'b1;
            if (ar_hs)  cR <= cR + 1'b1;
        end

    // last-arrival periods, core_clk cycles
    reg [27:0] pf_cnt = 0, pl_cnt = 0, pv_cnt = 0;
    reg [27:0] pF_per = 0, pL_per = 0, pV_per = 0;
    always @(posedge clk_core or negedge rst_core)
        if (!rst_core) begin
            pf_cnt <= 0; pl_cnt <= 0; pv_cnt <= 0;
            pF_per <= 0; pL_per <= 0; pV_per <= 0;
        end else begin
            if (cam_e)  begin pF_per <= pf_cnt; pf_cnt <= 0; end
            else        pf_cnt <= pf_cnt + 1'b1;
            if (line_e) begin pL_per <= pl_cnt; pl_cnt <= 0; end
            else        pl_cnt <= pl_cnt + 1'b1;
            if (disp_e) begin pV_per <= pv_cnt; pv_cnt <= 0; end
            else        pv_cnt <= pv_cnt + 1'b1;
        end

    // longest camera-pclk silent window this tick (core cycles): a healthy
    // pclk shows 2..6; a dropout of ~52us would show ~6500
    // ---- pclk-domain raw href timing (measured in pclk units: NO aliasing) ----
    // T = period between raw href rises; U = href high duration. A healthy
    // sensor shows T/U constant (e.g. T=3488 U=2560). Bimodal T => sensor-side
    // line timing really varies; constant T => the core-domain pL bimodality
    // is our own measurement artifact.
    reg [15:0] tcnt = 0, ucnt = 0;
    reg [15:0] T_per = 0, U_per = 0;
    reg        href_d2 = 0;
    always @(posedge cam_pclk or negedge rst_core)
        if (!rst_core) begin
            tcnt <= 0; ucnt <= 0; T_per <= 0; U_per <= 0; href_d2 <= 0;
        end else begin
            href_d2 <= cam_href;
            if (cam_href & ~href_d2) begin T_per <= tcnt; tcnt <= 0; end
            else if (!(&tcnt)) tcnt <= tcnt + 16'd1;
            if (cam_href) ucnt <= ucnt + 16'd1;
            else if (href_d2) begin U_per <= ucnt; ucnt <= 0; end  // latch ONLY at fall edge (was: overwritten to 0 every low cycle)
        end

    wire tick_end;   // forward decl (assigned at tick counter below)
    reg        pclks_d = 1'b0;
    reg [24:0] cPC = 25'd0;   // pclk cycles (counted via detected rises)
    reg [19:0] gap_cnt = 20'd0, gap_max = 20'd0;
    always @(posedge clk_core or negedge rst_core)
        if (!rst_core) begin
            pclks_d <= 1'b0; gap_cnt <= 20'd0; gap_max <= 20'd0;
        end else begin
            pclks_d <= cam_pclk;
            if (tick_end) begin                     // snapshot side reads pre-clear value
                gap_max <= 20'd0;
                if (cam_pclk & ~pclks_d) gap_cnt <= 20'd0;
                else if (!(&gap_cnt)) gap_cnt <= gap_cnt + 20'd1;
            end
            else if (cam_pclk & ~pclks_d) begin      // pclk rising seen
                cPC <= cPC + 25'd1;
                if (gap_cnt > gap_max) gap_max <= gap_cnt;
                gap_cnt <= 20'd0;
            end else if (!(&gap_cnt))               // saturate at max
                gap_cnt <= gap_cnt + 20'd1;
        end

    reg [TICK_W-1:0] tick = 0;
    assign tick_end = &tick;                    // 2^25 core cycles (~0.268s @125MHz)
    reg [19:0] dF = 0, dV = 0, dA = 0, dR = 0;
    reg [15:0] dL = 0, dH = 0;
    reg [27:0] sPF = 0, sPL = 0, sPV = 0, sPX = 0;
    reg [23:0] pF = 0, pV = 0, pA = 0, pR = 0;
    reg [15:0] pL_c = 0, pH = 0;
    reg [24:0] pPC = 0;
    reg [23:0] sPC = 0;
    reg [15:0] sT = 0, sU = 0;
    reg [24:0] pPX = 0, pSH = 0;
    reg [19:0] sSH = 0, sG = 0;
    reg        sI = 0;
    reg        evt = 0;
    always @(posedge clk_core or negedge rst_core)
        if (!rst_core) begin
            tick <= 0; dF <= 0; dV <= 0; dA <= 0; dR <= 0;
            sPF <= 0; sPL <= 0; sPV <= 0; sPX <= 0; sI <= 0;
            pF <= 0; pV <= 0; pA <= 0; pR <= 0; pPX <= 0; pSH <= 0; sSH <= 0; sG <= 0;
            pL_c <= 0; pH <= 0; dL <= 0; dH <= 0; pPC <= 0; sPC <= 0; sT <= 0; sU <= 0; evt <= 0;
        end else begin
            tick <= tick + 1'b1;
            if (tick_end) begin
                dF <= cF - pF; pF <= cF;
                dL <= cL - pL_c; pL_c <= cL;
                dH <= cH - pH;  pH <= cH;
                sPC <= cPC - pPC; pPC <= cPC;
                sT <= T_per[15:0]; sU <= U_per[15:0];
                dV <= cV - pV; pV <= cV;
                dA <= cA - pA; pA <= cA;
                dR <= cR - pR; pR <= cR;
                sPF <= pF_per; sPL <= pL_per; sPV <= pV_per;
                sPX <= {3'd0, (pix_cnt - pPX)};   // pix cycles in this tick (mod 2^25)
                pPX <= pix_cnt;
                sSH <= (short_cnt - pSH);         // short lines in this tick (20b)
                pSH <= short_cnt;
                sG  <= gap_max;                   // longest pclk gap this tick (gap block self-clears)
                sI  <= ci[2];
                evt <= ~evt;
            end
        end

    // ---------------- clk_sys domain: printer + uart ----------------
    localparam BIT_CYCLES = 234;               // 27e6/115200
    reg [2:0] es = 0;
    reg       evt_d = 0, run = 0;
    reg [6:0] idx = 0;
    reg [7:0] din = 0;
    reg       wr = 0;
    wire      busy;

    always @(posedge clk_sys or negedge rst_sysn)
        if (!rst_sysn) begin es <= 0; evt_d <= 0; end
        else begin es <= {es[1:0], evt}; evt_d <= es[2]; end
    wire evt_edge = es[2] ^ evt_d;             // snapshots stable around this edge

    function [7:0] hx(input [3:0] n);
        hx = (n < 4'd10) ? ("0" + n) : ("A" + n - 4'd10);
    endfunction
    //  "I=x X=xxxxxxx pL=xxxxxxx L=xxxx H=xxxx F=xxxx pF=xxxxxxx V=xx S=xxxxx G=xxxxx A=xxxxx R=xxxxx\r\n"
    function [7:0] ch(input [6:0] i);   // 97-char frame
        case (i)
            7'd0:  ch = "I";  7'd1:  ch = "=";  7'd2:  ch = sI ? "1" : "0";
            7'd3:  ch = " ";
            7'd4:  ch = "X";  7'd5:  ch = "=";
            7'd6:  ch = hx(sPX[27:24]); 7'd7:  ch = hx(sPX[23:20]);
            7'd8:  ch = hx(sPX[19:16]); 7'd9:  ch = hx(sPX[15:12]);
            7'd10: ch = hx(sPX[11:8]);  7'd11: ch = hx(sPX[7:4]);
            7'd12: ch = hx(sPX[3:0]);
            7'd13: ch = " ";
            7'd14: ch = "p"; 7'd15: ch = "L"; 7'd16: ch = "=";
            7'd17: ch = hx(sPL[27:24]); 7'd18: ch = hx(sPL[23:20]);
            7'd19: ch = hx(sPL[19:16]); 7'd20: ch = hx(sPL[15:12]);
            7'd21: ch = hx(sPL[11:8]);  7'd22: ch = hx(sPL[7:4]);
            7'd23: ch = hx(sPL[3:0]);
            7'd24: ch = " ";
            7'd25: ch = "L"; 7'd26: ch = "=";
            7'd27: ch = hx(dL[15:12]); 7'd28: ch = hx(dL[11:8]);
            7'd29: ch = hx(dL[7:4]);   7'd30: ch = hx(dL[3:0]);
            7'd31: ch = " ";
            7'd32: ch = "H"; 7'd33: ch = "=";
            7'd34: ch = hx(dH[15:12]); 7'd35: ch = hx(dH[11:8]);
            7'd36: ch = hx(dH[7:4]);   7'd37: ch = hx(dH[3:0]);
            7'd38: ch = " ";
            7'd39: ch = "F"; 7'd40: ch = "=";
            7'd41: ch = hx(dF[15:12]); 7'd42: ch = hx(dF[11:8]);
            7'd43: ch = hx(dF[7:4]);   7'd44: ch = hx(dF[3:0]);
            7'd45: ch = " ";
            7'd46: ch = "p"; 7'd47: ch = "F"; 7'd48: ch = "=";
            7'd49: ch = hx(sPF[27:24]); 7'd50: ch = hx(sPF[23:20]);
            7'd51: ch = hx(sPF[19:16]); 7'd52: ch = hx(sPF[15:12]);
            7'd53: ch = hx(sPF[11:8]);  7'd54: ch = hx(sPF[7:4]);
            7'd55: ch = hx(sPF[3:0]);
            7'd56: ch = " ";
            7'd57: ch = "V"; 7'd58: ch = "=";
            7'd59: ch = hx(dV[15:12]); 7'd60: ch = hx(dV[11:8]);
            7'd61: ch = hx(dV[7:4]);   7'd62: ch = hx(dV[3:0]);
            7'd63: ch = " ";
            7'd64: ch = "S"; 7'd65: ch = "=";
            7'd66: ch = hx(sSH[19:16]); 7'd67: ch = hx(sSH[15:12]);
            7'd68: ch = hx(sSH[11:8]);  7'd69: ch = hx(sSH[7:4]);
            7'd70: ch = hx(sSH[3:0]);
            7'd71: ch = " ";
            7'd72: ch = "G"; 7'd73: ch = "=";
            7'd74: ch = hx(sG[19:16]); 7'd75: ch = hx(sG[15:12]);
            7'd76: ch = hx(sG[11:8]);  7'd77: ch = hx(sG[7:4]);
            7'd78: ch = hx(sG[3:0]);
            7'd79: ch = " ";
            7'd80: ch = "A"; 7'd81: ch = "=";
            7'd82: ch = hx(dA[19:16]); 7'd83: ch = hx(dA[15:12]);
            7'd84: ch = hx(dA[11:8]);  7'd85: ch = hx(dA[7:4]);
            7'd86: ch = hx(dA[3:0]);
            7'd87: ch = " ";
            7'd88: ch = "R"; 7'd89: ch = "=";
            7'd90: ch = hx(dR[19:16]); 7'd91: ch = hx(dR[15:12]);
            7'd92: ch = hx(dR[11:8]);  7'd93: ch = hx(dR[7:4]);
            7'd94: ch = hx(dR[3:0]);
            7'd95: ch = " ";
            7'd96: ch = "P"; 7'd97: ch = "=";
            7'd98: ch = hx(sPC[23:20]); 7'd99: ch = hx(sPC[19:16]);
            7'd100: ch = hx(sPC[15:12]); 7'd101: ch = hx(sPC[11:8]);
            7'd102: ch = hx(sPC[7:4]);   7'd103: ch = hx(sPC[3:0]);
            7'd104: ch = " ";
            7'd105: ch = "T"; 7'd106: ch = "=";
            7'd107: ch = hx(sT[15:12]); 7'd108: ch = hx(sT[11:8]);
            7'd109: ch = hx(sT[7:4]);   7'd110: ch = hx(sT[3:0]);
            7'd111: ch = " ";
            7'd112: ch = "U"; 7'd113: ch = "=";
            7'd114: ch = hx(sU[15:12]); 7'd115: ch = hx(sU[11:8]);
            7'd116: ch = hx(sU[7:4]);   7'd117: ch = hx(sU[3:0]);
            7'd118: ch = 8'h0D; 7'd119: ch = 8'h0A;
            default: ch = 8'h00;
        endcase
    endfunction

    always @(posedge clk_sys or negedge rst_sysn)
        if (!rst_sysn) begin
            run <= 0; idx <= 0; wr <= 0; din <= 0;
        end else begin
            wr <= 1'b0;
            if (evt_edge && !run && !busy) begin
                run <= 1'b1; idx <= 0;
            end
            if (run && !busy && !wr) begin
                din <= ch(idx);
                wr  <= 1'b1;
                if (idx == 7'd119) run <= 1'b0;
                else idx <= idx + 1'b1;
            end
        end

    uart_tx #(.BIT_CYCLES(BIT_CYCLES)) u_tx (
        .clk (clk_sys), .rstn(rst_sysn), .wr(wr), .din(din), .busy(busy), .txd(txd)
    );
endmodule
