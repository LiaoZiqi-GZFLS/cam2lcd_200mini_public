`timescale 1ns/1ps
module tb_data_init_profile;
    parameter PROFILE = 0;
    reg sys_clk = 0, sys_rst_n = 0, cfg_end = 0;
    wire cfg_start, cfg_done;
    wire [23:0] cfg_data;

    data_init #(.SENSOR_PROFILE(PROFILE)) dut (
        .sys_clk(sys_clk), .sys_rst_n(sys_rst_n), .cfg_end(cfg_end),
        .cfg_start(cfg_start), .cfg_data(cfg_data), .cfg_done(cfg_done)
    );
    always #18.5 sys_clk = ~sys_clk;

    task chk(input integer idx, input [23:0] exp);
        begin
            if (dut.cfg_data_reg[idx] !== exp) begin
                $display("FAIL profile=%0d idx=%0d got=%06x exp=%06x",
                         PROFILE, idx, dut.cfg_data_reg[idx], exp);
                $fatal;
            end
        end
    endtask

    initial begin
        #100 sys_rst_n = 1;
        #100;
        chk(29,  (PROFILE==4) ? 24'h3A18_01 :
                 (PROFILE==3) ? 24'h3A18_04 : 24'h3A18_00);
        chk(30,  (PROFILE>=3) ? 24'h3A19_00 : 24'h3A19_F8);
        chk(230, (PROFILE>=2) ? 24'h3A02_04 : 24'h3A02_17);
        chk(231, (PROFILE>=2) ? 24'h3A03_C0 : 24'h3A03_10);
        chk(232, (PROFILE>=2) ? 24'h3A14_04 : 24'h3A14_17);
        chk(233, (PROFILE>=2) ? 24'h3A15_C0 : 24'h3A15_10);
        chk(248, (PROFILE>=3) ? 24'h3503_00 :
                 (PROFILE==2) ? 24'h3503_06 : 24'h3503_07);
        chk(249, 24'h3500_00);
        chk(250, (PROFILE==1) ? 24'h3501_26 : 24'h3501_4C);
        chk(251, 24'h3502_00);
        chk(252, 24'h350A_00);
        chk(253, 24'h350B_10);
        $display("PROFILE %0d PASS", PROFILE);
        $finish;
    end
endmodule
