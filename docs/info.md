<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

tt_um_von_neumann_cpu4 is an ultra-compact 4-bit Von Neumann microprocessor designed specifically for silicon fabrication through Tiny Tapeout.

Compact Architecture (55 Flip-Flops): Integrates an 8-bit Program Counter (PC), primary accumulator (A), auxiliary/index register (B), high pointer (PTR_H) for indirect addressing, Instruction Register (IR), and status flags (Zero and Carry).

Glitch-Free Multiplexed External Bus: Multiplexes 8-bit addresses over a 4-bit bus (ADDR_MUX) using an ALE signal to drive an external 74HC373 latch, addressing up to 256 nibbles split between EEPROM (0x00–0x7F, write-protected by default) and SRAM (0x80–0xFF), with hardware WAIT state support.

8-State FSM & Unified ALU: Manages variable-length instructions (1, 2, or 3 nibbles), a single-adder unified ALU, and a registered step-by-step write sequence (Setup -> Pulse -> Hold) to prevent bus contention or glitches on external memories.

16-Instruction ISA & I/O: Supports arithmetic/logic operations (ADD, ADC, SUB, AND, XOR, SHR), direct (LDA, STA) and indirect (LDX, STX) memory access, conditional jumps (JMP, JZ, JC), dedicated input ports, and a 4-bit GPIO port with per-pin direction control.

## How to test

Connect external memory: Use a 74HC373 latch controlled by ALE (uo_out[4]) and ADDR_MUX (uo_out[3:0]) to reconstruct the 8-bit address bus. Connect a 4-bit EEPROM (0x00–0x7F via /ROM_CS on uo_out[5]) and SRAM (0x80–0xFF via /RAM_CS on uo_out[6]) in parallel, sharing R/W# (uo_out[7]) and the bidirectional data bus uio[3:0].

Load the program: Store 4-bit nibble instructions in EEPROM starting at 0x00 (1 nibble for ALU/register ops 0x0–0x7, 2 nibbles for INP/OUT/LDI 0x8–0xA, and 3 nibbles for memory/jumps 0xB–0xF).

Boot the CPU: Set ena = 1 and WAIT (ui_in[7]) to 0. Hold rst_n = 0 for at least 2 clk cycles, then set rst_n = 1 to start execution from 0x00.

Use I/O: Read dedicated inputs via ui_in[6:0], or set GPIO[3:0] (uio[7:4]) pin directions with OUT 1 (0x9, 0x1) before writing output data with OUT 0 (0x9, 0x0).

## External hardware

74HC373 Transparent Latch: Latches the upper address nibble (ADDR[7:4]) from uo_out[3:0] (ADDR_MUX) using the ALE signal (uo_out[4]).

Parallel 4-bit EEPROM (0x00–0x7F): Stores program instructions and constants; selected via /ROM_CS (uo_out[5]), controlled by R/W# (uo_out[7]), and connected to the 4-bit bidirectional data bus (uio[3:0]).

Parallel 4-bit SRAM (0x80–0xFF): Provides read/write data memory; selected via /RAM_CS (uo_out[6]), sharing the reconstructed 8-bit address bus, R/W#, and uio[3:0].

Optional I/O Peripherals: Push-buttons/switches on ui_in[6:0] (IN_PORT0 and IN_PORT1), LEDs or digital sensors on uio[7:4] (GPIO[3:0]), and a pull-down resistor (or slow-memory wait circuit) on ui_in[7] (WAIT).
