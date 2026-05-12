RTL := rtl/crc32.sv rtl/rmii_rx.sv rtl/rmii_tx.sv rtl/eth_rx.sv \
       rtl/eth_tx.sv rtl/systolic16.sv rtl/gemm_engine.sv rtl/tensorlink_top.sv

VFLAGS := --cc --build -j 4 -O3 --top-module tensorlink_top \
          -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNSIGNED

all: sim host

sim: obj_dir/tensorlink_sim

obj_dir/tensorlink_sim: $(RTL) sim/sim_main.cpp
	verilator $(VFLAGS) $(RTL) --exe ../sim/sim_main.cpp \
	          -o tensorlink_sim -CFLAGS "-std=c++17 -O2"

host: host/tlk

host/tlk: host/tlk.cpp host/protocol.h
	$(CXX) -std=c++17 -O2 -o $@ host/tlk.cpp

selftest: sim
	./obj_dir/tensorlink_sim --selftest

bridge: sim
	./obj_dir/tensorlink_sim

bit:
	vivado -mode batch -source vivado/build.tcl

clean:
	rm -rf obj_dir host/tlk vivado/out

.PHONY: all sim host selftest bridge bit clean
