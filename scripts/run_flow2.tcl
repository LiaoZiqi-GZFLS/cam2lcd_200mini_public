# cam2lcd2: tutorial-family rebuild (single camera 1280x720 -> scale -> fram_buf -> LCD)
set root "D:/code/PDS/cam2lcd_200mini"
set project_dir "$root/proj2"
set project_file "$project_dir/cam2lcd2.pds"
if {[file exists $project_dir]} { file delete -force $project_dir }

create_project $project_file -synthesize_tool 2 -family Logos2 -device PG2L200H -package FBB676 -speedgrade -6

# top + display side
add_design "$root/rtl/cam2lcd2_top.v"
add_design "$root/rtl/pll_80m.v"
add_design "$root/rtl/sync_vg.v"
add_design "$root/rtl/uart_tx.v"
add_design "$root/rtl/cam_dbg.v"
add_design "$root/rtl/video_scale_nn.v"
add_design "$root/rtl/video_gauss3x3.v"

# vendor camera (board-proven init + capture)
add_design "$root/rtl/camera/camera.v"
add_design "$root/rtl/camera/camera_data.v"
add_design "$root/rtl/camera/data_init.v"
add_design "$root/rtl/camera/SCCB.v"

# official tutorial family (fram_buf pipeline)
foreach f [glob "$root/rtl/tutorial/*.v"] { add_design $f }

# buffer FIFO IPs (idf groups include-type files)
add_design "$root/ip/wr_fram_buf/wr_fram_buf.idf"
add_design "$root/ip/wr_fram_buf/wr_fram_buf.v"
foreach f [glob -nocomplain "$root/ip/wr_fram_buf/rtl/*.v"] { add_design $f }
add_design "$root/ip/rd_fram_buf/rd_fram_buf.idf"
add_design "$root/ip/rd_fram_buf/rd_fram_buf.v"
foreach f [glob -nocomplain "$root/ip/rd_fram_buf/rtl/*.v"] { add_design $f }

# DDR3 IP
set ip "$root/ip/DDR_200H"
add_design "$ip/DDR_200H.idf"
add_design "$ip/DDR_200H.v"
add_design "$ip/DDR_200H_ddrphy_top.v"
foreach f [glob -nocomplain "$ip/rtl/*.vp"]  { add_design $f }
foreach f [glob -nocomplain "$ip/rtl/*.v"]   { add_design $f }
foreach f [glob -nocomplain "$ip/rtl/ddrphy/*.vp"]    { add_design $f }
foreach f [glob -nocomplain "$ip/rtl/ddrphy/*.v"]     { add_design $f }
foreach f [glob -nocomplain "$ip/rtl/mcdq_ctrl/*.vp"] { add_design $f }
foreach f [glob -nocomplain "$ip/rtl/mcdq_ctrl/*.v"]  { add_design $f }
foreach f [glob -nocomplain "$ip/rtl/pll/*.vp"]       { add_design $f }

add_constraint "$root/constraints/cam2lcd2.fdc"
add_constraint "$root/constraints/ddr_200H.fdc"

puts "=== compile ==="
compile -verilog_standard SystemVerilog
puts "=== synthesize -ads ==="
synthesize -ads
puts "=== dev_map ==="
dev_map -override_pcf false
puts "=== pnr ==="
# seed 1 leaves WNS=-29 ps after the hold-fix pass; seed 2 gives +124 ps
pnr -strategy 3 -gplace_seed 2 -gplace_times 1 -action_timeout 150 -force_to_run
puts "=== bitstream ==="
gen_bit_stream -force_to_run
puts "=== CAM2LCD2 FLOW DONE ==="
