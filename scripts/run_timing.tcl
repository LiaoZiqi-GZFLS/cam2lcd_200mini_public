set project_file "D:/code/PDS/cam2lcd_200mini/proj2/cam2lcd2.pds"
open_project $project_file
puts "=== report_timing ==="
catch { report_timing -force_to_run } m
puts $m
puts "=== REPORT DONE ==="
