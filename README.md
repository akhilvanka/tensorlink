# tensorlink

An Ethernet-attached INT8 matrix-multiply accelerator for the Digilent
Nexys A7-100T, driven from a Star64 (RISC-V) host over a direct
100BASE-TX link. The FPGA speaks raw ARP/IPv4/UDP in RTL — no soft CPU,
no vendor MAC IP — and runs a 16x16 output-stationary systolic array
behind it. The host tool tiles big GEMMs into 16x16x32 jobs, keeps a
few in flight, and accumulates partial tiles.

The same host binary talks to the Verilator simulation and to the real
board: the sim harness bridges a UDP socket onto the RMII pins, so
`tlk bench 127.0.0.1` and `tlk bench 192.168.1.77` exercise the
identical RTL.

## numbers

The array does 256 MACs/cycle at 50 MHz — 25.6 GOPS peak. A 100 Mbit
wire can feed it about 0.1 GOPS of work. That gap is the point: the
project is an honest end-to-end measurement of an accelerator dying of
memory bandwidth, with the roofline visible in `tlk bench` output next
to a CPU baseline.

## layout

    rtl/         CRC-32, RMII MAC, streaming ARP/IPv4/UDP parser and
                 framer, systolic array, job engine, board wrapper
    sim/         Verilator harness: UDP socket <-> RMII bridge, selftest
    host/        tlk — info / test / bench, plain C++17 + BSD sockets
    constraints/ Nexys A7 pins
    vivado/      batch bitstream build

## protocol

One UDP datagram per job, port 5005, everything big-endian.

    TLKQ  seq u32, flags u16, k u16 (1..32), A[16][k] i8, B[k][16] i8
    TLKR  seq u32, status u16, k u16, C[16][16] i32
    TLKP  seq u32                      -> TLKI info reply

The parser is buffer-less: header fields are captured at fixed byte
offsets as the frame streams through, payload goes straight into the
staging RAMs, and a commit pulse fires at end of frame only if the FCS
residue checks out. Frames that fail any check are dropped; recovery
from lost or dropped datagrams is entirely the host's retransmit.

## run it

    make selftest          # ARP, INFO, GEMM vs reference, drop cases
    make bridge            # simulated board on udp 127.0.0.1:5005
    ./host/tlk test 127.0.0.1
    ./host/tlk bench 127.0.0.1 5005 128 128 128

Needs Verilator 5.x and a C++17 compiler. `host/` builds unchanged on
the Star64.

Hardware: `make bit` (Vivado), program the board, give the Star64 a
static 192.168.1.x address on a direct cable, and point `tlk` at
192.168.1.77. The seven-segment display counts completed jobs.
