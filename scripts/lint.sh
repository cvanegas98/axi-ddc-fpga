#!/bin/bash
# checks the rtl for common mistakes (widths that don't match, signals nobody
# uses, latches) with every verilator warning on. any warning is a fail, and
# CI runs this on every push. warnings that are fine are listed in
# scripts/lint.vlt with the reason.
#   bash scripts/lint.sh

cd "$(dirname "$0")/.."
verilator --lint-only -Wall --timing --top-module ddc_uart_top \
    scripts/lint.vlt rtl/*.sv rtl/uart/*.sv tb/fake_xadc.sv && echo "lint clean"
