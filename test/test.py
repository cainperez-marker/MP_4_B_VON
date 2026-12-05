# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge


def safe_int(sig):
    try:
        return int(sig.value)
    except ValueError:
        return 0


@cocotb.test()
async def test_project(dut):
    dut._log.info("Start")

    # Reloj de 10 us (100 kHz)
    clock = Clock(dut.clk, 10, unit="us")
    cocotb.start_soon(clock.start())

    # Memoria externa emulada: EEPROM (0x00..0x7F) y SRAM (0x80..0xFF)
    eeprom = [0] * 128
    sram = [0] * 128

    # Programa en nibbles: Suma 5 + 3 = 8, saca por GPIO y guarda en SRAM[0x80]
    program = [
        0xA, 0xF,        # 0x00: LDI 0xF     -> A = 15
        0x9, 0x1,        # 0x02: OUT 1       -> GPIO_DDR = 0xF (salidas)
        0xA, 0x5,        # 0x04: LDI 5       -> A = 5
        0x6,             # 0x06: MAB         -> B = 5
        0xA, 0x3,        # 0x07: LDI 3       -> A = 3
        0x0,             # 0x09: ADD         -> A = 3 + 5 = 8
        0x9, 0x0,        # 0x0A: OUT 0       -> GPIO_OUT = 8
        0xC, 0x8, 0x0,   # 0x0C: STA 0x80    -> SRAM[0x80] = 8
        0xD, 0x0, 0xF,   # 0x0F: JMP 0x0F    -> Bucle infinito al terminar
    ]
    for idx, nibble in enumerate(program):
        eeprom[idx] = nibble

    # Secuencia de Reset síncrono
    dut._log.info("Reset")
    dut.ena.value = 1
    dut.ui_in.value = 0   # WAIT = 0, puertos de entrada en 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1

    dut._log.info("Running 5 + 3 = 8 program on tt_um_von_neumann_cpu4")
    latch_74hc373 = 0

    # Emular el bus externo (74HC373 + EEPROM + SRAM) en cada flanco de bajada
    for _ in range(80):
        await FallingEdge(dut.clk)

        uo = safe_int(dut.uo_out)
        uio_out_val = safe_int(dut.uio_out)
        uio_oe_val = safe_int(dut.uio_oe)

        addr_mux = uo & 0xF
        ale = (uo >> 4) & 0x1
        rom_cs_n = (uo >> 5) & 0x1
        ram_cs_n = (uo >> 6) & 0x1
        rw_n = (uo >> 7) & 0x1

        # Latch transparente 74HC373 controlado por ALE
        if ale == 1:
            latch_74hc373 = addr_mux

        full_addr = (latch_74hc373 << 4) | addr_mux

        # Escritura en SRAM / EEPROM cuando /CS=0 y R/W#=0
        if ram_cs_n == 0 and rw_n == 0:
            sram[full_addr & 0x7F] = uio_out_val & 0xF
        elif rom_cs_n == 0 and rw_n == 0:
            eeprom[full_addr & 0x7F] = uio_out_val & 0xF

        # Lectura de EEPROM / SRAM cuando /CS=0 y R/W#=1
        if rom_cs_n == 0 and rw_n == 1:
            mem_rd = eeprom[full_addr & 0x7F]
        elif ram_cs_n == 0 and rw_n == 1:
            mem_rd = sram[full_addr & 0x7F]
        else:
            mem_rd = 0

        # Conducir DATA_IN solo cuando el CPU no está escribiendo en el bus
        if (uio_oe_val & 0xF) == 0:
            dut.uio_in.value = mem_rd & 0xF

    # Verificar resultados en pines físicos y en SRAM
    gpio_out = (safe_int(dut.uio_out) >> 4) & 0xF
    gpio_ddr = (safe_int(dut.uio_oe) >> 4) & 0xF

    dut._log.info(f"Resultado: GPIO_OUT={gpio_out}, GPIO_DDR={gpio_ddr:#x}, SRAM[0x80]={sram[0]}")

    assert gpio_ddr == 0xF, f"Se esperaba GPIO_DDR=0xF, se obtuvo {gpio_ddr:#x}"
    assert gpio_out == 8, f"Se esperaba GPIO_OUT=8 (5+3), se obtuvo {gpio_out}"
    assert sram[0] == 8, f"Se esperaba SRAM[0x80]=8, se obtuvo {sram[0]}"
