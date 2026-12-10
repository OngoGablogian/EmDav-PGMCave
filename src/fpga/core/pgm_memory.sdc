# AS4C32M16MSA-6BIN, Alliance Memory rev 1.0, AC characteristics.
# CL3 tAC=5.5, tOH=2.5, setup=2.0, hold=1.0 ns. Allow 0.3 ns
# output flight mismatch and 0.6 ns round trip. PCB delays are estimates.
set pgm_mem_pll [get_pins -compatibility_mode {ic|pll|mf_pllbase_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}]
create_generated_clock -name pgm_dram -source $pgm_mem_pll -invert [get_ports dram_clk]
set pgm_dram_out [get_ports {dram_a[*] dram_ba[*] dram_dq[*] dram_dqm[*] dram_ras_n dram_cas_n dram_we_n dram_cke}]
set_output_delay -clock pgm_dram -max 2.3 $pgm_dram_out
set_output_delay -clock pgm_dram -min -1.3 $pgm_dram_out
set_input_delay -clock pgm_dram -max 6.1 [get_ports {dram_dq[*]}]
set_input_delay -clock pgm_dram -min 2.5 [get_ports {dram_dq[*]}]

# The -1.25 ns PLL samples the previous SDRAM beat ~13.75 ns after its
# launch, ~3.75 ns into the next beat's clock-to-pin round trip. Check
# setup to the later sample. TimeQuest derives hold against the immediately
# subsequent SDRAM launch (3.75 ns); overriding hold would skip a beat.
set pgm_read_sample [get_registers {*|sdram|pin_sample[*]}]
set_multicycle_path -setup -end 2 -from [get_clocks pgm_dram] -to $pgm_read_sample

# AS1C8M16PL-70BIN, asynchronous multiplexed bus. One address hold
# cycle after ADV rises, four 20 ns write cycles, five read cycles after
# OE falls. tAA=70, tOE=20, tWP=45, tAVH=2 ns. Include pin routing in
# these windows with 14 ns output and 8 ns input. The 100 ns read window leaves 78 ns for tAA=70; address hold is at least 20 - 14 = 6 ns. No clock on CRAM.
set pgm_cram_out [get_ports {cram0_dq[*] cram0_a[*] cram0_oe_n cram0_we_n cram0_adv_n cram0_ce0_n cram0_ce1_n cram0_cre cram0_lb_n cram0_ub_n}]
set_max_delay 14.0 -from [get_registers {*|protect_memory|*}] -to $pgm_cram_out
set_max_delay 8.0 -from [get_ports {cram0_dq[*]}] -to [get_registers {*|protect_memory|read_data[*]}]
# CRAM1 (same part) holds savestates: ss_memory, the same controller. Its pins
# sit in another bank, so allow 16 ns out / 10 ns in (26 of the 30 ns left
# by the 100 ns read window; address hold 20 - 16 = 4 ns >= tAVH).
set pgm_cram1_out [get_ports {cram1_dq[*] cram1_a[*] cram1_oe_n cram1_we_n cram1_adv_n cram1_ce0_n cram1_ce1_n cram1_cre cram1_lb_n cram1_ub_n}]
set_max_delay 16.0 -from [get_registers {*|ss_memory|*}] -to $pgm_cram1_out
set_max_delay 10.0 -from [get_ports {cram1_dq[*]}] -to [get_registers {*|ss_memory|read_data[*]}]
# AS6C2016-55BIN async SRAM; 4 board clocks per DMA word gives 80 ns.
# 80 - 11 - 10 = 59 ns for SRAM tAA=55 and PCB propagation.
set_max_delay 11.0 -from [get_registers {*|pgm_inst|*}] -to [get_ports {sram_a[*] sram_dq[*] sram_oe_n sram_we_n sram_lb_n sram_ub_n}]
set_max_delay 10.0 -from [get_ports {sram_dq[*]}] -to [get_registers {*|pgm_inst|*}]
