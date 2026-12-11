//=============================================================================
// cam2lcd2_top: camera -> DDR3 -> 7" LCD pass-through, rebuilt on the
// OFFICIAL tutorial family (紫光同创图像视频教程源码: fram_buf/wr_buf/rd_buf/
// wr_rd_ctrl_top + sync_vg) -- the same family as YeshenCore camera_* (tb_fb
// sim-validated read-back at exactly 1024x600x16).
//
// Path:  dual-OV5640 module on J10; KEY2 (B22) selects camera 0 or 1
//          -> cmos_8_16bit 1280x720 RGB565 (pixel_clk = PCLK/2)
//          -> 1024-px column crop -> fram_buf (H_NUM=1024, V_NUM=720)
//          -> AXI -> DDR_200H -> display read 600 rows
//          -> RGB565->RGB888 (zero pad) -> LCD (J26, 1024x600)
//
// Dual-camera control:
//   KEY2 (B22) toggles the selected sensor; LED2 (E18) and a 32x32 corner
//   marker show the state (green = camera 0, red = camera 1).  KEY0 (C22) is
//   the board system reset; KEY1 (C23) is unused here.
//   A glitch-free pixel-clock mux selects the camera clock; the capture is
//   reset on switch.  The panel is blanked ~1.5 s at power-up and ~0.5 s after
//   a switch, hiding the DDR first-frame and AEC/AWB settling transients.
//
// Sensor: P4 = full-auto AEC with the AGC ceiling fixed at 1x, 15 fps
// (VTS 2448, max exposure 2432 lines), auto AWB.
//=============================================================================
module cam2lcd2_top#(
    parameter TEST_PATTERN         = 0          ,// back to camera feed
    parameter TEST2               = 0          ,// 0: real camera pins -> cmos_8_16bit (injection proved cmos fix clean on screen)
    parameter MARKER_TEST         = 0          ,// markers OFF (diagnostics done: edge wrap closed at fix29)
    parameter MEM_ROW_ADDR_WIDTH   = 15         ,
    parameter MEM_COL_ADDR_WIDTH   = 10         ,
    parameter MEM_BADDR_WIDTH      = 3          ,
    parameter MEM_DQ_WIDTH         = 32         ,
    parameter MEM_DQS_WIDTH        = 32/8
)(
    input   wire                        sys_clk        ,//27Mhz
    input   wire                        clk_p          ,
    input   wire                        clk_n          ,
    input   wire                        rst_in         ,
    input   wire                        key1           ,
    output  wire                        led1           ,
    input   wire                        key2           ,
    output  wire                        led2           ,
    // DDR3
    output  wire                        mem_rst_n      ,
    output  wire                        mem_ck         ,
    output  wire                        mem_ck_n       ,
    output  wire                        mem_cke        ,
    output  wire                        mem_cs_n       ,
    output  wire                        mem_ras_n      ,
    output  wire                        mem_cas_n      ,
    output  wire                        mem_we_n       ,
    output  wire                        mem_odt        ,
    output  wire [MEM_ROW_ADDR_WIDTH-1:0] mem_a         ,
    output  wire [MEM_BADDR_WIDTH-1:0]    mem_ba        ,
    inout   wire [MEM_DQS_WIDTH-1:0]      mem_dqs       ,
    inout   wire [MEM_DQS_WIDTH-1:0]      mem_dqs_n     ,
    inout   wire [MEM_DQ_WIDTH-1:0]       mem_dq        ,
    output  wire [MEM_DQS_WIDTH-1:0]      mem_dm        ,
    output  wire                        heart_beat_led ,
    output  reg                         cam_led0       ,
    // camera 0 (Double-OV5640 module, J10 busA)
    input   wire                        camera_clk_0   ,
    input   wire [7:0]                   camera_data_0  ,
    input   wire                        camera_href_0  ,
    input   wire                        camera_vsync_0 ,
    output  wire                        SCL_0          ,
    output  wire                        SDA_0          ,
    output  wire                        cam_rst_0      ,
    // camera 1 (dual-OV5640 module, bus B)
    input   wire                        camera_clk_1   ,
    input   wire [7:0]                   camera_data_1  ,
    input   wire                        camera_href_1  ,
    input   wire                        camera_vsync_1 ,
    output  wire                        SCL_1          ,
    output  wire                        SDA_1          ,
    output  wire                        cam_rst_1      ,
    // 7" RGB LCD (screen on J26)
    output  wire                        lcd_pclk       ,
    output  wire                        lcd_de         ,
    output  wire                        lcd_hs         ,
    output  wire                        lcd_vs         ,
    output  wire                        lcd_pwm        ,
    output  wire [7:0]                   lcd_r          ,
    output  wire [7:0]                   lcd_g          ,
    output  wire [7:0]                   lcd_b          ,
    // bring-up debug status line (board console, 115200)
    output  wire                         uart_txd
);
parameter MEM_DATA_BITS = 256;
parameter CTRL_ADDR_WIDTH = MEM_ROW_ADDR_WIDTH + MEM_BADDR_WIDTH + MEM_COL_ADDR_WIDTH;

//=============================================================================
// clocks: pix_clk = PLL 51.923MHz (panel pixel clock); core_clk from DDR IP
//=============================================================================
wire pix_clk;
wire locked0;
pll u_pll (
    .clkout0(),          // unused
    .clkout1(pix_clk),
    .clkout2(),
    .lock(locked0),
    .clkin1(sys_clk)
);
wire rst_n = locked0 & rst_in;

reg [24:0] hb_cnt = 25'd0;
always @(posedge pix_clk or negedge rst_n)
    if (!rst_n) hb_cnt <= 25'd0;
    else hb_cnt <= hb_cnt + 1'b1;
assign heart_beat_led = hb_cnt[24];

//=============================================================================
// camera: vendor engine (PWDN/RESET delays + 248-register 720p config table)
// wf_wr_* are in camera_clk_0 domain (raw 1280x720 RGB565 capture)
//=============================================================================
wire        cam_write_en_0;
wire [15:0] cam_data_0;
wire        cam_vsync_0;      // normalized vsync OUT of camera.v (drives the pipeline)
wire        cam_href_0;
wire        cam_init_done_0;
wire        ddr_init_done;   // declared before first use (camera .ddr_init) to avoid implicit net

camera camera_inst0(
    /*input   wire            */.clk           ( sys_clk             )  ,
    /*input   wire            */.rst_n         ( rst_n               )  ,
    /*output  wire            */.SCL           ( SCL_0               )  ,
    /*output  wire            */.SDA           ( SDA_0               )  ,
    /*input   wire            */.camera_clk    ( camera_clk_0        )  ,
    /*input   wire    [7:0]   */.camera_data   ( camera_data_0       )  ,
    /*input   wire            */.camera_herf   ( camera_href_0       )  ,
    /*input   wire            */.camera_vsync  ( camera_vsync_0      )  ,
    /*input   wire            */.ddr_init      ( ddr_init_done       )  ,
    /*output  wire            */.camera_rstn   ( cam_rst_0           )  ,
    /*output  wire            */.camera_pwnd   ()                    ,
    /*output  wire            */.init_done     ( cam_init_done_0     )  ,
    /*output  wire    [15:0]  */.wf_wr_data    ( cam_data_0          )  ,   //RGB565
    /*output  wire            */.wf_wr_en      ( cam_write_en_0      )  ,
    /*output  wire            */.vs            ( cam_vsync_0         )  ,
    /*output  wire            */.hs            ( cam_href_0          )  ,
    /*output  wire            */.sop           ()                    ,
    /*output  wire            */.eop           ()
);

wire cam_init_done_1;
camera camera_inst1(
    /*input   wire            */.clk           ( sys_clk             )  ,
    /*input   wire            */.rst_n         ( rst_n               )  ,
    /*output  wire            */.SCL           ( SCL_1               )  ,
    /*output  wire            */.SDA           ( SDA_1               )  ,
    /*input   wire            */.camera_clk    ( camera_clk_1        )  ,
    /*input   wire    [7:0]   */.camera_data   ( camera_data_1       )  ,
    /*input   wire            */.camera_herf   ( camera_href_1       )  ,
    /*input   wire            */.camera_vsync  ( camera_vsync_1      )  ,
    /*input   wire            */.ddr_init      ( ddr_init_done       )  ,
    /*output  wire            */.camera_rstn   ( cam_rst_1           )  ,
    /*output  wire            */.camera_pwnd   ()                    ,
    /*output  wire            */.init_done     ( cam_init_done_1     )  ,
    /*output  wire    [15:0]  */.wf_wr_data    ()                    ,
    /*output  wire            */.wf_wr_en      ()                    ,
    /*output  wire            */.vs            ()                    ,
    /*output  wire            */.hs            ()                    ,
    /*output  wire            */.sop           ()                    ,
    /*output  wire            */.eop           ()
);

// camera activity LED (vendor counter block, cam0 only)
reg [27:0] cam_cnt_0;
reg        cam_cnt_flag_0;
always @(posedge camera_clk_0 or negedge rst_n) begin
    if (!rst_n) begin
        cam_cnt_0 <= 28'd0;
        cam_cnt_flag_0 <= 1'b0;
    end
    else if(cam_cnt_0 == 28'd24_000_000) begin
        cam_cnt_0 <= 28'd0;
        cam_cnt_flag_0 <= 1'b1;
    end
    else begin
        cam_cnt_0 <= cam_cnt_0 + 28'd1;
        cam_cnt_flag_0 <= 1'b0;
    end
end
always @(posedge camera_clk_0 or negedge rst_n) begin
    if (!rst_n)
        cam_led0 <= 1'b1;
    else if(cam_cnt_flag_0)
        cam_led0 <= ~cam_led0;
end

//=============================================================================
// RAW capture -> cmos_8_16bit rectifier (the tutorial's own camera front-end)
//
// ROOT CAUSE of the black screen (A/B sim-proven, scripts/tb_wr_buf.v):
// camera_data.v's wf_wr_en = add_cnt_h && cnt_h[0] is a 1-cycle-per-pixel
// STROBE, but wr_buf's drain trigger counts x_cnt over consecutive wr_en
// cycles and clears it on any gap (x_cnt > H_NUM-20 -> rd_pulse -> ddr_wreq).
// A strobe leaves x_cnt oscillating 0/1 => rd_pulse NEVER fires => line RAM
// never drains => DDR stays 0 => black screen. wr_buf contract = a CONTINUOUS
// per-line envelope with one pixel per wr_clk (matches HDMI de_in / sobel_de
// / cmos_8_16bit de_o in the official examples).
//
// cmos_8_16bit (sha256-identical copy of the tutorial source) does exactly
// the needed shaping: pclk/2 pixel clock + envelope de_o (1280 pixel_clk
// cycles per 2560-pclk href line) + continuous 16-bit pixels.
// camera.v is kept for its board-proven PWDN/RESET/SCCB sequence only; its
// data-path outputs (wf_wr_*/vs/hs) are left dangling and get optimized.
//=============================================================================
reg  [7:0] cam_d_d0;
reg        cam_href_d0, cam_vsync_d0;
// Capture on NEGVEDGE of pclk: the sensor launches data on the rising edge,
// so the falling edge samples mid-eye (half period of setup AND hold) instead
// of racing the launch edge. No set_input_delay exists for this bus, so the
// rising-edge capture had unanalyzed, placement-dependent margins -- the
// convicted source of the systematic color corruption (sensor line timing was
// clean H~=L, yet output garbled; the wr-injected pattern test was perfect).
always @(negedge camera_clk_0 or negedge rst_n) begin
    if (!rst_n) begin
        cam_d_d0 <= 8'd0;
        cam_href_d0 <= 1'b0;
        cam_vsync_d0 <= 1'b0;
    end else begin
        cam_d_d0 <= camera_data_0;
        cam_href_d0 <= camera_href_0;
        cam_vsync_d0 <= camera_vsync_0;
    end
end

reg  [7:0] cam1_d_d0;
reg        cam1_href_d0, cam1_vsync_d0;
always @(negedge camera_clk_1 or negedge rst_n) begin
    if (!rst_n) begin
        cam1_d_d0 <= 8'd0;
        cam1_href_d0 <= 1'b0;
        cam1_vsync_d0 <= 1'b0;
    end else begin
        cam1_d_d0 <= camera_data_1;
        cam1_href_d0 <= camera_href_1;
        cam1_vsync_d0 <= camera_vsync_1;
    end
end

// KEY2 (B22, active low) toggles the selected camera; LED2 = camera 1.
reg [1:0]  k2_sync;
reg [18:0] k2_cnt;
reg        k2_fired;
reg        sel_cam;
always @(posedge sys_clk or negedge rst_n) begin
    if (!rst_n) begin
        k2_sync <= 2'b11; k2_cnt <= 19'd0; k2_fired <= 1'b0; sel_cam <= 1'b0;
    end else begin
        k2_sync <= {k2_sync[0], key2};
        if (!k2_sync[1]) begin
            if (k2_cnt != 19'h7FFFF)
                k2_cnt <= k2_cnt + 19'd1;
            else if (!k2_fired) begin
                k2_fired <= 1'b1;
                sel_cam  <= ~sel_cam;
            end
        end else begin
            k2_cnt   <= 19'd0;
            k2_fired <= 1'b0;
        end
    end
end
assign led2 = sel_cam;

// Glitch-free 2:1 pixel-clock mux (enables change on the falling edges).
reg s0a, s0b, s1a, s1b;
always @(posedge camera_clk_0) begin s0a <= sel_cam; s0b <= s0a; end
always @(posedge camera_clk_1) begin s1a <= sel_cam; s1b <= s1a; end
reg en0, en1;
always @(negedge camera_clk_0 or negedge rst_n)
    if (!rst_n) en0 <= 1'b1; else en0 <= ~s0b;
always @(negedge camera_clk_1 or negedge rst_n)
    if (!rst_n) en1 <= 1'b0; else en1 <= s1b;
wire cam_clk_mux = (camera_clk_0 & en0) | (camera_clk_1 & en1);

// Hold the capture reset across a switch so the new camera re-primes cleanly.
reg        sel_d;
reg [19:0] sw_cnt;
reg        sw_rst;
always @(posedge sys_clk or negedge rst_n) begin
    if (!rst_n) begin sel_d <= 1'b0; sw_cnt <= 7'd0; sw_rst <= 1'b0; end
    else begin
        sel_d <= sel_cam;
        if (sel_cam != sel_d) begin sw_cnt <= 20'd27000; sw_rst <= 1'b1; end
        else if (sw_cnt != 20'd0) begin sw_cnt <= sw_cnt - 20'd1; sw_rst <= 1'b1; end
        else sw_rst <= 1'b0;
    end
end
wire cmos_rst_n = (sel_cam ? cam_init_done_1 : cam_init_done_0) & ~sw_rst;

// Post-switch display blank (~0.5 s @27MHz): the write-side frame address and
// DDR bank take a few frames to re-align after the camera changes; show black
// until they settle instead of tearing.
reg [25:0] pblank;
reg        rst_d;
always @(posedge sys_clk or negedge rst_n) begin
    if (!rst_n) begin pblank <= 26'd0; rst_d <= 1'b0; end
    else begin
        rst_d <= 1'b1;
        if (!rst_d)
            pblank <= 26'd40_000_000;   // ~1.5 s power-up blank
        else if (sel_cam != sel_d)
            pblank <= 26'd13_500_000;   // ~0.5 s camera-switch blank
        else if (pblank != 26'd0)
            pblank <= pblank - 26'd1;
    end
end
reg pb1, pb2;
always @(posedge pix_clk or negedge rst_n) begin
    if (!rst_n) begin pb1 <= 1'b0; pb2 <= 1'b0; end
    else begin pb1 <= (pblank != 26'd0); pb2 <= pb1; end
end

wire [7:0] cam_d_sel   = sel_cam ? cam1_d_d0   : cam_d_d0;
wire       cam_href_sel = sel_cam ? cam1_href_d0 : cam_href_d0;
wire       cam_vs_sel   = sel_cam ? cam1_vsync_d0 : cam_vsync_d0;

wire       cam_pixel_clk;   // pclk/2, produced by cmos_8_16bit after 1st vs rise
wire       cam_de16;
wire [15:0] cam_data16;

cmos_8_16bit u_cmos16 (
    .pclk      ( cam_clk_mux    ),
    .rst_n     ( cmos_rst_n     ),   // gate capture until SCCB config done (tutorial: cmos_init_done)
    .pdata_i   ( cap_d           ),
    .de_i      ( cap_href        ),
    .vs_i      ( cap_vs          ),
    .pixel_clk ( cam_pixel_clk   ),
    .de_o      ( cam_de16        ),   // CONTINUOUS per-line envelope (wr_buf contract)
    .pdata_o   ( cam_data16      )    // one pixel per pixel_clk
);

// vsync (camera_clk domain) -> pixel_clk domain for wr_fsync (same source,
// pixel_clk is pclk/2, 2FF is sufficient)
reg vsync_pd1, vsync_pd2;
always @(posedge cam_pixel_clk or negedge rst_n) begin
    if (!rst_n) begin
        vsync_pd1 <= 1'b0;
        vsync_pd2 <= 1'b0;
    end else begin
        vsync_pd1 <= cam_vsync_d0;
        vsync_pd2 <= vsync_pd1;
    end
end

//=============================================================================
// WRITE-side column crop: keep only the first 1024 pixels of each line.
//
// ROOT CAUSE of the "garbled" screen (结构推导 + rd_fram_buf 参数证实):
// rd_buf fetches RD_LINE_NUM beats (640 words = the FULL 1280-pixel line)
// into rd_fram_buf every display line, but the display only consumes 512
// words (1024 px). That is a +128-word drift PER LINE inside the ring ->
// read pointer lags further and further behind -> display line k shows a
// mix of camera lines floor(0.8k) -> full-screen shear = 花.
// The tutorial family contract is H_NUM == display H_ACT (1920==1920;
// YeshenCore tb_fb validated 1024==1024) -- it has no width-crop support.
// Fix: crop columns at the WRITE side so H_NUM=1024 makes wr/rd line
// accounting identical; vertical crop (600 of 720) needs no change because
// both sides derive their DDR stride from the same H_NUM.
//=============================================================================
reg [10:0] col_cnt;
always @(posedge cam_pixel_clk or negedge rst_n) begin
    if (!rst_n)
        col_cnt <= 11'd0;
    else if (!cam_de16)
        col_cnt <= 11'd0;
    else if (col_cnt < 11'd1024)
        col_cnt <= col_cnt + 11'd1;
end
wire cam_de1024 = cam_de16 & (col_cnt < 11'd1024);

//=============================================================================
// FRAME sync from ACTIVE-BLANKING GAP (root fix for sof phase error).
//
// Old logic fired sof on the FALL of counted line 720. line_no starts
// counting at SCCB-done which can land MID-first-frame, so the 720-count
// locked a boot-time phase offset (~10 lines early here): the camera's true
// frame tail kept being written into DDR rows 0..k of the next buffer frame
// -> stable band at screen top (marker test: k~=10 rows of bottom-cyan).
// The same timing also raced line720's own drain (rd_rst vs the in-flight
// burst) -> read-window phase flipped 0/+16px frame-to-frame (left/right
// marker-band flicker).
//
// New logic: camera vertical blanking ~26ms vs any inter-line gap <0.1ms
// (14x+ margin). Fire a one-shot sof after the envelope stays low for
// BLANK_TH pixel_clks (~1.16ms @51.9MHz): sof lands dead in the true frame
// gap -- AFTER line720 fully drained (race impossible) and phase-correct
// regardless of when counting started (self-aligns after frame 1).
//=============================================================================
localparam [16:0] BLANK_TH = 17'd60000;  // ~1.16ms @51.9MHz pixel_clk
reg [16:0] blank_cnt = 17'd0;
reg        sof1 = 1'b0;
always @(posedge cam_pixel_clk or negedge rst_n) begin
    if (!rst_n) begin
        blank_cnt <= 17'd0;
        sof1      <= 1'b0;
    end else if (cam_de1024) begin
        blank_cnt <= 17'd0;
        sof1      <= 1'b0;
    end else if (blank_cnt <= BLANK_TH) begin
        blank_cnt <= blank_cnt + 17'd1;
        sof1      <= (blank_cnt == BLANK_TH);      // one-shot at threshold
    end else begin
        sof1 <= 1'b0;                              // hold, never re-fire
    end
end

reg [10:0] line_no = 0;
reg        de_d = 1'b0;
reg [4:0]  sof_sh = 5'd0;      // widen sof1 to 5 pixel_clk cycles for the
always @(posedge cam_pixel_clk or negedge rst_n) begin  // ddr_clk 3FF sampler
    if (!rst_n) begin
        line_no <= 11'd0;
        de_d    <= 1'b0;
        sof_sh  <= 5'd0;
    end else begin
        de_d <= cam_de1024;
        sof_sh <= {sof_sh[3:0], sof1};
        if (cam_de1024 & ~de_d)
            line_no <= line_no + 11'd1;
        if (sof1)
            line_no <= 11'd0;
    end
end
wire frame_sof = |sof_sh;

// short-line counter (pixel domain): cam_de16 falls before reaching 1024 px
reg        de16_d = 1'b0;
reg [24:0] short_cnt = 25'd0;
always @(posedge cam_pixel_clk or negedge rst_n) begin
    if (!rst_n) begin
        de16_d    <= 1'b0;
        short_cnt <= 25'd0;
    end else begin
        de16_d <= cam_de16;
        if (~cam_de16 & de16_d & (col_cnt < 11'd1024))   // envelope shorter than H_NUM
            short_cnt <= short_cnt + 25'd1;
    end
end

//=============================================================================
// sync_vg: 1024x600 timing @ pix_clk (panel-proven numbers, hwtest-verified)
//=============================================================================
wire vs_reg, hs_reg, de_reg;
wire [11:0] x_act, y_act;
sync_vg #(
    .X_BITS ( 4'd12 ),
    .Y_BITS ( 4'd12 ),
    .V_TOTAL( 12'd635 ),
    .V_FP   ( 12'd12  ),
    .V_BP   ( 12'd20  ),
    .V_SYNC ( 12'd3   ),
    .V_ACT  ( 12'd600 ),
    .H_TOTAL( 12'd1344),
    .H_FP   ( 12'd160 ),
    .H_BP   ( 12'd140 ),
    .H_SYNC ( 12'd20  ),
    .H_ACT   ( 12'd1024)
) u_vg (
    .clk    ( pix_clk ),
    .rstn   ( rst_n   ),
    .vs_out ( vs_reg  ),
    .hs_out ( hs_reg  ),
    .de_out ( de_reg  ),
    .x_act  ( x_act   ),
    .y_act  ( y_act   )
);

//=============================================================================
// AXI wires -> DDR_200H (block copied verbatim from the vendor demo wiring)
//=============================================================================
wire [CTRL_ADDR_WIDTH-1:0]  axi_awaddr      ;
wire [3:0]                  axi_awid        ;
wire [3:0]                  axi_awlen       ;
wire                        axi_awready     ;
wire                        axi_awvalid     ;
wire [MEM_DQ_WIDTH*8-1:0]   axi_wdata       ;
wire [MEM_DQ_WIDTH-1:0]     axi_wstrb       ;
wire                        axi_wready      ;
wire                        axi_wlast       ;
wire [CTRL_ADDR_WIDTH-1:0]  axi_araddr      ;
wire [3:0]                  axi_arid        ;
wire [3:0]                  axi_arlen       ;
wire                        axi_arready     ;
wire                        axi_arvalid     ;
wire [MEM_DQ_WIDTH*8-1:0]   axi_rdata       ;
wire [3:0]                  axi_rid         ;
wire                        axi_rlast       ;
wire                        axi_rvalid      ;

wire        core_clk;

GTP_INBUFGDS #(
    .IOSTANDARD("DEFAULT"),
    .TERM_DIFF("ON")
) u_gtp (
    .O(clk_125Mhz),
    .I(clk_p),
    .IB(clk_n)
);
wire clk_125Mhz;

DDR_200H DDR_200H_inst (
    .ref_clk                   (clk_125Mhz        ),
    .resetn                    (rst_n             ),
    .ddr_init_done             (ddr_init_done     ),
    .pll_lock                  (                  ),
    .core_clk                  (core_clk          ),
    .phy_pll_lock              (                  ),
    .gpll_lock                 (                  ),
    .rst_gpll_lock             (                  ),
    .ddrphy_cpd_lock           (                  ),
    .axi_awaddr                (axi_awaddr        ),
    .axi_awuser_ap             (1'b0              ),
    .axi_awuser_id             (axi_awid          ),
    .axi_awlen                 (axi_awlen         ),
    .axi_awready               (axi_awready       ),
    .axi_awvalid               (axi_awvalid       ),
    .axi_wdata                 (axi_wdata         ),
    .axi_wstrb                 (axi_wstrb         ),
    .axi_wready                (axi_wready        ),
    .axi_wusero_id             (                  ),
    .axi_wusero_last           (axi_wlast         ),
    .axi_araddr                (axi_araddr        ),
    .axi_aruser_ap             (1'b0              ),
    .axi_aruser_id             (axi_arid          ),
    .axi_arlen                 (axi_arlen         ),
    .axi_arready               (axi_arready       ),
    .axi_arvalid               (axi_arvalid       ),
    .axi_rdata                 (axi_rdata         ),
    .axi_rid                   (axi_rid           ),
    .axi_rlast                 (axi_rlast         ),
    .axi_rvalid                (axi_rvalid        ),
    .apb_clk                   (1'b0              ),
    .apb_rst_n                 (1'b1              ),
    .apb_sel                   (1'b0              ),
    .apb_enable                (1'b0              ),
    .apb_addr                  (8'b0              ),
    .apb_write                 (1'b0              ),
    .apb_ready                 (                 ),
    .apb_wdata                 (16'b0             ),
    .apb_rdata                 (                 ),
    .mem_rst_n                 (mem_rst_n         ),
    .mem_ck                    (mem_ck            ),
    .mem_ck_n                  (mem_ck_n          ),
    .mem_cke                   (mem_cke           ),
    .mem_cs_n                  (mem_cs_n          ),
    .mem_ras_n                 (mem_ras_n         ),
    .mem_cas_n                 (mem_cas_n         ),
    .mem_we_n                  (mem_we_n          ),
    .mem_odt                   (mem_odt           ),
    .mem_a                     (mem_a             ),
    .mem_ba                    (mem_ba            ),
    .mem_dm                    (mem_dm            ),
    .mem_dqs                   (mem_dqs           ),
    .mem_dqs_n                 (mem_dqs_n         ),
    .mem_dq                    (mem_dq            ),
    // debug / init ties -- VERBATIM from the board-proven v1 top (cam2lcd_top.v).
    // The one non-zero input here, dbg_ddrphy_rst_n=1, keeps the PHY reset
    // controller out of debug-reset; leaving it unconnected ties it to 0 =>
    // PHY held in reset => ddr_init_done never asserts => the whole write
    // chain gets constant-folded (rd_pulse stuck at 0) => black screen.
    .dbg_gate_start(1'b0),                      // input
    .dbg_cpd_start(1'b0),                        // input
    .dbg_ddrphy_rst_n(1'b1),                  // input
    .dbg_gpll_scan_rst(1'b0),                // input
    .samp_position_dyn_adj(1'b0),        // input
    .init_samp_position_even(32'd0),    // input [31:0]
    .init_samp_position_odd(32'd0),      // input [31:0]
    .wrcal_position_dyn_adj(1'b0),      // input
    .init_wrcal_position(32'd0),            // input [31:0]
    .force_read_clk_ctrl(1'b0),            // input
    .init_slip_step(16'd0),                      // input [15:0]
    .init_read_clk_ctrl(12'd0),              // input [11:0]
    .debug_calib_ctrl(),                  // output [33:0]
    .dbg_slice_status(),                  // output [67:0]
    .dbg_slice_state(),                    // output [87:0]
    .debug_data(),                              // output [275:0]
    .dbg_dll_upd_state(),                // output [1:0]
    .debug_gpll_dps_phase(),          // output [8:0]
    .dbg_rst_dps_state(),                // output [2:0]
    .dbg_tran_err_rst_cnt(),          // output [5:0]
    .dbg_ddrphy_init_fail(),          // output
    .debug_cpd_offset_adj(1'b0),          // input
    .debug_cpd_offset_dir(1'b0),          // input
    .debug_cpd_offset(10'd0),                  // input [9:0]
    .debug_dps_cnt_dir0(),              // output [9:0]
    .debug_dps_cnt_dir1(),              // output [9:0]
    .ck_dly_en(1'b0),                                // input
    .init_ck_dly_step(8'h0),                  // input [7:0]
    .ck_dly_set_bin(),                      // output [7:0]
    .align_error(),                            // output
    .debug_rst_state(),                    // output [3:0]
    .debug_cpd_state()                     // output [3:0]
);

//=============================================================================
// TEST_PATTERN generator (pixel domain): static deterministic pattern.
// Replaces the camera feeds into fram_buf; if the screen flickers with THIS,
// the wr-ring/AXI/DDR/rd-ring/display chain is guilty; if it is rock-stable,
// the chain is innocent and the residual flicker is camera-side (e.g. AGC
// gain noise in darkness).
//=============================================================================
reg [10:0] t_pix  = 11'd0;
reg [9:0]  t_line = 10'd0;
reg [4:0]  t_sof  = 5'd0;
always @(posedge cam_pixel_clk or negedge rst_n) begin
    if (!rst_n) begin
        t_pix <= 11'd0; t_line <= 10'd0; t_sof <= 5'd0;
    end else begin
        t_sof <= {t_sof[3:0], 1'b0};
        if (t_pix == 11'd1283) begin
            t_pix <= 11'd0;
            if (t_line == 10'd719) begin
                t_line <= 10'd0;
                t_sof[0] <= 1'b1;              // frame pulse every 720 lines
            end else
                t_line <= t_line + 10'd1;
        end else
            t_pix <= t_pix + 11'd1;
    end
end
wire        t_env  = (t_pix < 11'd1024);
wire [15:0] t_data = {t_line[5:0], t_pix[9:0]};   // static grid: row-tint x column-code
wire        t_sof_p = |t_sof;

// feed muxes
// MARKER overlay (write side, camera path): geometric ruler for edge-wrap.
//   rows 0..15   = magenta  (normal: display top edge must be magenta)
//   rows 719..704= cyan     (display NEVER reads rows>=600 -> any cyan on
//                            screen = frame-tail wrapped to top, band height = k)
//   cols 0..15   = red      (left edge ruler; red AT RIGHT EDGE = line-head
//                            wrapped to tail, band width = delta)
wire [15:0] mk_data = (line_no < 11'd16)     ? 16'hF81F :
                      (line_no >= 11'd704)   ? 16'h07FF :
                      (col_cnt < 11'd16)     ? 16'hF800 :
                      (col_cnt >= 11'd1008)  ? 16'h07E0 :
                                               cam_data16;
wire [15:0] cam_data_mk = MARKER_TEST ? mk_data : cam_data16;
wire        wr_fsync_m = TEST_PATTERN ? t_sof_p   : frame_sof;
wire        wr_en_m    = TEST_PATTERN ? t_env     : cam_de1024;
wire [15:0] wr_data_m  = TEST_PATTERN ? t_data    : cam_data_mk;

//=============================================================================
// fram_buf: tutorial family, line-structured addressing, first-frame gate
//   vin  : camera_clk_0 domain (scaled 1024x600 stream)
//   vout : pix_clk domain
//   ddr  : core_clk domain (AXI straight to the DDR IP)
//=============================================================================
wire vs_out_r, hs_out_r, de_o;
wire [15:0] rgb565;

fram_buf #(
    .MEM_ROW_WIDTH    ( MEM_ROW_ADDR_WIDTH ),
    .MEM_COLUMN_WIDTH ( MEM_COL_ADDR_WIDTH  ),
    .MEM_BANK_WIDTH   ( MEM_BADDR_WIDTH     ),
    .MEM_DQ_WIDTH     ( MEM_DQ_WIDTH        ),
    .H_NUM            ( 12'd1024            ),
    .V_NUM            ( 12'd720             ),
    .PIX_WIDTH        ( 16                  )
) u_fram (
    .ddr_clk       ( core_clk       ),
    .ddr_rstn      ( ddr_init_done  ),
    .vin_clk       ( cam_pixel_clk  ),
    .wr_fsync      ( wr_fsync_m     ),
    .wr_en         ( wr_en_m        ),
    .wr_data       ( wr_data_m      ),
    .vout_clk      ( pix_clk        ),
    .rd_fsync      ( vs_reg         ),
    .rd_en         ( de_reg         ),
    .vout_de       ( de_o           ),
    .vout_data     ( rgb565         ),
    .init_done     (                ),
    .axi_awaddr    ( axi_awaddr     ),
    .axi_awid      ( axi_awid       ),
    .axi_awlen     ( axi_awlen      ),
    .axi_awsize    (                ),
    .axi_awburst   (                ),
    .axi_awready   ( axi_awready    ),
    .axi_awvalid   ( axi_awvalid    ),
    .axi_wdata     ( axi_wdata      ),
    .axi_wstrb     ( axi_wstrb      ),
    .axi_wlast     ( axi_wlast      ),
    .axi_wvalid    (                ),
    .axi_wready    ( axi_wready     ),
    .axi_bid       ( 4'd0           ),
    .axi_araddr    ( axi_araddr     ),
    .axi_arid      ( axi_arid       ),
    .axi_arlen     ( axi_arlen      ),
    .axi_arsize    (                ),
    .axi_arburst   (                ),
    .axi_arvalid   ( axi_arvalid    ),
    .axi_arready   ( axi_arready    ),
    .axi_rready    (                ),
    .axi_rdata     ( axi_rdata      ),
    .axi_rvalid    ( axi_rvalid     ),
    .axi_rlast     ( axi_rlast      ),
    .axi_rid       ( axi_rid        )
);

//=============================================================================
// bring-up telemetry: per-tick status line on board console (115200)
//   "F=cam_frames V=disp_frames A=write_bursts R=read_bursts"
// verdict ratios (freq-independent): A/F=2880, R/V=2400, V/F~2.03
//=============================================================================
//=============================================================================
// TEST2 injector: deterministic stream generated in the camera_clk_0 domain
// and injected at cmos_8_16bit's INPUT (pdata/de/vs muxes below). Covers
// [cmos pairing -> ÷2 pixel domain -> wr_buf -> DDR -> display] while
// bypassing BOTH the sensor and the raw pin capture. Stable output here means
// that whole span is clean and the residual artifacts live in the raw-pin
// capture / sensor side; garbling here convicts cmos_8_16bit internals.
//=============================================================================
reg [11:0] g_pos  = 12'd0;
reg [9:0]  g_line = 10'd0;
always @(posedge camera_clk_0 or negedge rst_n) begin
    if (!rst_n) begin
        g_pos <= 12'd0; g_line <= 10'd0;
    end else if (g_pos == 12'd2935) begin
        g_pos <= 12'd0;
        g_line <= (g_line == 10'd739) ? 10'd0 : (g_line + 10'd1);
    end else
        g_pos <= g_pos + 12'd1;
end
wire       g_href = (g_pos < 12'd2560);
wire [7:0] g_data = g_pos[7:0] ^ {g_line[1:0], 6'b000000};   // sawtooth + per-line tint
wire       g_vs   = (g_line == 10'd0) && (g_pos < 12'd40);    // frame pulse

// capture -> cmos input mux
wire [7:0] cap_d    = TEST2 ? g_data    : cam_d_sel;
wire       cap_href = TEST2 ? g_href    : cam_href_sel;
wire       cap_vs   = TEST2 ? g_vs      : cam_vs_sel;

cam_dbg u_dbg (
    .clk_core  ( core_clk       ),
    .rst_core  ( ddr_init_done  ),
    .cam_frm   ( frame_sof      ),
    .cam_de    ( cam_de1024     ),
    .cam_init  ( sel_cam ? cam_init_done_1 : cam_init_done_0),
    .disp_frm  ( vs_reg         ),
    .aw_hs     ( axi_awvalid & axi_awready ),
    .ar_hs     ( axi_arvalid & axi_arready ),
    .pix_cnt   ( hb_cnt         ),
    .short_cnt ( short_cnt      ),
    .cam_pclk  ( cam_clk_mux    ),
    .cam_href  ( cam_href_sel   ),
    .cam_de16  ( cam_de16       ),
    .clk_sys   ( sys_clk        ),
    .rst_sysn  ( rst_n          ),
    .txd       ( uart_txd       )
);

//=============================================================================
// output stage (tutorial style): register timing+data together on pix_clk,
// panel samples at lcd_pclk rising (= pix_clk falling) -> half-cycle margin.
// Panel HS/VS active low => invert.
//=============================================================================
reg        vs_r, hs_r, de_r;
reg [7:0]  r_r, g_r, b_r;
always @(posedge pix_clk or negedge rst_n) begin
    if (!rst_n) begin
        vs_r <= 1'b0; hs_r <= 1'b0; de_r <= 1'b0;
        r_r <= 8'd0; g_r <= 8'd0; b_r <= 8'd0;
    end else begin
        vs_r <= vs_reg;
        hs_r <= hs_reg;
        de_r <= de_o & ~pb2;
        if (pb2) begin
            r_r <= 8'd0; g_r <= 8'd0; b_r <= 8'd0;
        end else if (de_o && (x_act < 12'd32) && (y_act < 12'd32)) begin
            // camera marker: green = cam0, red = cam1
            r_r <= sel_cam ? 8'hFF : 8'h00;
            g_r <= sel_cam ? 8'h00 : 8'hFF;
            b_r <= 8'h00;
        end else begin
            r_r  <= {rgb565[15:11], 3'd0};
            g_r  <= {rgb565[10:5],  2'd0};
            b_r  <= {rgb565[4:0],   3'd0};
        end
    end
end

assign lcd_pclk = ~pix_clk;
assign lcd_vs   = ~vs_r;
assign lcd_hs   = ~hs_r;
assign lcd_de   = de_r;
assign lcd_pwm  = 1'b1;
assign lcd_r    = r_r;
assign lcd_g    = g_r;
assign lcd_b    = b_r;
assign led1     = 1'b1;

endmodule
