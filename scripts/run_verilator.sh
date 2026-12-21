#!/bin/bash
# builds and runs every testbench in verilator, same thing CI does.
# needs verilator 5 (for --timing). usage, from anywhere:
#   bash scripts/run_verilator.sh
# exits non zero if any tb fails.
# (--verilate-jobs 1 because 5.020 sometimes crashes on exit with more)

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$repo/build_verilator
mkdir -p "$work"
cp "$repo"/vectors/*.txt "$repo"/rtl/*.mem "$work"   # tbs open these by bare name

fail=0
for tb in tb_nco_mixer tb_cic_decim tb_comp_fir tb_ddc_core \
          tb_tone_source tb_async_fifo tb_cfg_cdc tb_ddc_regs tb_xadc_source tb_uart_axil_bridge tb_ddc_uart_top; do
    if ! verilator --binary --timing --assert -Wno-fatal -Wno-WIDTH --verilate-jobs 1 --build-jobs 0 \
            --Mdir "$work/obj_$tb" --top-module $tb -o sim \
            "$repo"/rtl/*.sv "$repo"/rtl/uart/*.sv "$repo/tb/fake_xadc.sv" "$repo/tb/$tb.sv" > "$work/$tb.build.log" 2>&1; then
        echo "FAIL $tb (didn't build, see build_verilator/$tb.build.log)"
        fail=1
        continue
    fi
    (cd "$work" && "./obj_$tb/sim" > "$tb.log" 2>&1)
    if grep -q "^PASS $tb" "$work/$tb.log"; then
        grep "^PASS $tb" "$work/$tb.log"
    else
        echo "FAIL $tb"
        tail -20 "$work/$tb.log"
        fail=1
    fi
done
exit $fail
