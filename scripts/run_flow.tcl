# cam2lcd_200mini: dual OV5640 -> DDR3 -> 7" LCD (1024x600) pass-through, one-shot flow.
set root "D:/code/PDS/cam2lcd_200mini"
set project_dir "$root/proj"
set project_file "$project_dir/cam2lcd.pds"
if {[file exists $project_dir]} { file delete -force $project_dir }

create_project $project_file -synthesize_tool 2 -family Logos2 -device PG2L200H -package FBB676 -speedgrade -6

# top + adapted display side
add_design "$root/rtl/cam2lcd_top.v"
add_design "$root/rtl/pll_80m.v"
add_design "$root/rtl/sync_vg.v"
add_design "$root/rtl/timing_gen_xy.v"
add_design "$root/rtl/video_rect_read_data.v"
add_design "$root/rtl/video_scale_down.v"
add_design "$root/rtl/cmos_write_req_gen.v"

# vendor camera (init + DVP capture)
add_design "$root/rtl/camera/camera.v"
add_design "$root/rtl/camera/camera_data.v"
add_design "$root/rtl/camera/data_init.v"
add_design "$root/rtl/camera/SCCB.v"

# frame buffer / axi / arbitration
foreach f [glob -nocomplain "$root/rtl/frame_ddr3/*.v"] { add_design $f }

# async FIFO IPs
foreach d {afifo_16i_64o_512 afifo_64i_16o_128} {
    add_design "$root/ip/$d/$d.idf"
    add_design "$root/ip/$d/$d.v"
    foreach f [glob -nocomplain "$root/ip/$d/rtl/*.v"] { add_design $f }
}

# DDR3 IP (PG2L200H)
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

add_constraint "$root/constraints/cam2lcd.fdc"
add_constraint "$root/constraints/ddr_200H.fdc"   ;# after cam2lcd (needs its ref_clk/camera groups)

puts "=== compile ==="
compile -verilog_standard SystemVerilog
puts "=== synthesize -ads ==="
synthesize -ads
puts "=== dev_map ==="
dev_map -override_pcf false
puts "=== pnr ==="
pnr -strategy 3 -gplace_seed 0 -gplace_times 1 -action_timeout 150 -force_to_run
puts "=== bitstream ==="
gen_bit_stream -force_to_run
puts "=== CAM2LCD FLOW DONE ==="
