/*
 * Copyright (c) 2024 Your Name
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_von_neumann_cpu4 (
input wire [7:0] ui_in, // [7]=WAIT, [6:4]=IN_PORT1, [3:0]=IN_PORT0
output wire [7:0] uo_out, // [7]=R/W#, [6]=/RAM_CS, [5]=/ROM_CS, [4]=ALE, [3:0]=ADDR_MUX
input wire [7:0] uio_in, // [7:4]=GPIO_IN, [3:0]=DATA_IN (desde EEPROM y SRAM en paralelo)
output wire [7:0] uio_out, // [7:4]=GPIO_OUT, [3:0]=DATA_OUT (hacia EEPROM y SRAM en paralelo)
output wire [7:0] uio_oe, // [7:4]=GPIO_DDR, [3:0]=DATA_OE
input wire ena, // Siempre 1 cuando el tile está activo

input wire clk, // Reloj del sistema
input wire rst_n // Reset síncrono activo en bajo
);
// -------------------------------------------------------------------------
// Estados Explícitos de la Unidad de Control (8 estados exactos en 3 bits)
// -------------------------------------------------------------------------
localparam [2:0] S0_FETCH_OP = 3'd0; // Lee Opcode en MEM[PC], PC++
localparam [2:0] S1_DEC_EXEC = 3'd1; // Ejecuta ALU/Reg/IO o lanza LDX/STX o lee ADDR_HI
localparam [2:0] S2_FETCH_LO = 3'd2; // Lee ADDR_LO para LDA/STA o resuelve saltos
localparam [2:0] S3_MEM_RD = 3'd3; // Ciclo de datos de lectura (LDA y LDX): A <= DATA_IN
localparam [2:0] S4_WR_ADDR = 3'd4; // Fija página ALE de escritura y activa R/W#=0 + DATA_OE
localparam [2:0] S5_WR_SETUP = 3'd5; // 1 ciclo de Setup con ADDR, DATA y R/W#=0 estables
localparam [2:0] S6_WR_PULSE = 3'd6; // Pulso registrado libre de glitches en /RAM_CS o /ROM_CS
localparam [2:0] S7_WR_HOLD = 3'd7; // 1 ciclo de Hold tras subir /CS antes de soltar R/W#
// -------------------------------------------------------------------------
// Mapa de 16 Opcodes Primarios (Sub-opcodes en 0x8 para LDX y 0x9 para STX)
// -------------------------------------------------------------------------
localparam [3:0] OP_ADD = 4'h0; // {C, A} <= A + B
localparam [3:0] OP_ADC = 4'h1; // {C, A} <= A + B + C
localparam [3:0] OP_SUB = 4'h2; // {C, A} <= A - B (C=1 sin préstamo)
localparam [3:0] OP_AND = 4'h3; // A <= A & B
localparam [3:0] OP_XOR = 4'h4; // A <= A ^ B
localparam [3:0] OP_SHR = 4'h5; // A <= {0, A[3:1]}, C <= A[0]
localparam [3:0] OP_MAB = 4'h6; // B <= A (también carga nibble bajo del puntero)
localparam [3:0] OP_MBA = 4'h7; // A <= B
localparam [3:0] OP_INP_LDX = 4'h8; // sub[3]=0: INP 0..4 | sub[3]=1 (0x8): LDX A <= MEM[{PTR_H,B}]
localparam [3:0] OP_OUT_STX = 4'h9; // sub[3]=0: OUT 0..3 | sub[3]=1 (0x8): STX MEM[{PTR_H,B}] <= A
localparam [3:0] OP_LDI = 4'hA; // A <= #imm4
localparam [3:0] OP_LDA = 4'hB; // Lectura directa: A <= MEM[addr8] (EEPROM o SRAM)
localparam [3:0] OP_STA = 4'hC; // Escritura directa: MEM[addr8] <= A (SRAM o EEPROM desbloq.)
localparam [3:0] OP_JMP = 4'hD; // PC <= addr8
localparam [3:0] OP_JZ = 4'hE; // Si Z==1: PC <= addr8
localparam [3:0] OP_JC = 4'hF; // Si C==1: PC <= addr8

// -------------------------------------------------------------------------
// Registros Síncronos del Microprocesador (Total exacto: 55 Flip-Flops D)
// -------------------------------------------------------------------------
reg [7:0] pc; // Contador de Programa unificado (8 bits)
reg [3:0] ir; // Registro de Instrucción (4 bits)
reg [3:0] mar_h; // Registro de Dirección de Memoria Alto (4 bits)
reg [3:0] mar_l; // Registro de Dirección de Memoria Bajo (4 bits)
reg [3:0] reg_a; // Acumulador principal A (4 bits)
reg [3:0] reg_b; // Registro auxiliar / índice bajo B (4 bits)
reg [3:0] ptr_h; // Puntero alto PTR_H para direccionamiento indirecto {PTR_H, B}
reg [3:0] gpio_out; // Registro de salida para GPIO[3:0]
reg [3:0] gpio_ddr; // Dirección pin a pin de GPIO[3:0] (1=Salida, 0=Entrada Hi-Z)
reg rom_we_en; // Candado de escritura en EEPROM 0x00..0x7F (0=Bloq, 1=Hab)
reg [3:0] latched_hi; // Caché de página alta retenida en el latch externo 74HC373
reg ale_valid; // Indica si el 74HC373 contiene una página válida tras reset
reg ale_r; // Salida ALE registrada libre de glitches hacia el 74HC373
reg ale_hold; // Mantiene ADDR[7:4] estable durante pulso y hold de ALE
reg wr_oe_r; // Registro libre de glitches para R/W#=0 y DATA_OE=1111
reg wr_cs_r; // Registro libre de glitches para el pulso de escritura en /CS
reg reg_z; // Bandera Zero (1 bit)
reg reg_c; // Bandera Carry / No-Borrow (1 bit)
reg [2:0] state; // Estado actual de la FSM (3 bits)
// -------------------------------------------------------------------------
// Interfaz de Bus Unificado (BIU) y Detección de Cambio de Página ALE
// -------------------------------------------------------------------------
wire [3:0] data_in = uio_in[3:0];
wire wait_in = ui_in[7];
// state[2]==0 abarca S0..S3; state[2]==1 abarca exactamente S4..S7 (ciclos de escritura)
wire mem_wr_state = state[2];
wire mem_rd_req = (!mem_wr_state) && (
(state == S0_FETCH_OP) ||
((state == S1_DEC_EXEC) && ir[3]) ||
(state == S2_FETCH_LO) ||
(state == S3_MEM_RD)

);
wire mem_req = mem_rd_req | mem_wr_state;
wire [7:0] target_addr = ((state == S3_MEM_RD) || mem_wr_state) ? {mar_h, mar_l} : pc;
// Solicita actualizar el 74HC373 solo si cambia el nibble alto ADDR[7:4]
wire need_ale = mem_req && (!ale_valid || (target_addr[7:4] != latched_hi));
wire wr_allowed = mar_h[3] ? 1'b1 : rom_we_en; // mar_h[3]==1 es SRAM; 0 es EEPROM
// -------------------------------------------------------------------------
// ALU Unificada (1 solo sumador) y Multiplexor de Entradas
// -------------------------------------------------------------------------
wire [3:0] alu_b = (ir == OP_SUB) ? ~reg_b : reg_b;
wire alu_cin = (ir == OP_ADC) ? reg_c :
(ir == OP_SUB) ? 1'b1 : 1'b0;
wire [4:0] alu_sum = {1'b0, reg_a} + {1'b0, alu_b} + {4'b0000, alu_cin};
reg [3:0] inp_mux;
always @(*) begin
if (data_in[2]) begin
inp_mux = ptr_h; // INP 4: Lee puntero alto PTR_H
end else begin
case (data_in[1:0])
2'd0: inp_mux = uio_in[7:4]; // INP 0: Pines físicos GPIO[3:0]
2'd1: inp_mux = ui_in[3:0]; // INP 1: Puerto dedicado IN_PORT0
2'd2: inp_mux = {rom_we_en, ui_in[6:4]}; // INP 2: {ROM_WE_EN, IN_PORT1}
2'd3: inp_mux = gpio_out; // INP 3: Latch interno GPIO_OUT
endcase
end
end
// Camino único hacia reg_a: sintetiza la bandera Z con una sola compuerta NOR4
reg [3:0] a_next;
reg a_we;
always @(*) begin

a_next = reg_a;
a_we = 1'b0;
if (state == S3_MEM_RD) begin
a_next = data_in;
a_we = 1'b1;
end else if (state == S1_DEC_EXEC) begin
case (ir)
OP_ADD,
OP_ADC,
OP_SUB: begin
a_next = alu_sum[3:0];
a_we = 1'b1;
end
OP_AND: begin
a_next = reg_a & reg_b;
a_we = 1'b1;
end
OP_XOR: begin
a_next = reg_a ^ reg_b;
a_we = 1'b1;
end
OP_SHR: begin
a_next = {1'b0, reg_a[3:1]};
a_we = 1'b1;
end
OP_MBA: begin
a_next = reg_b;
a_we = 1'b1;
end
OP_INP_LDX: begin
if (!data_in[3]) begin
a_next = inp_mux; // Solo para INP 0..4; LDX escribe en S3_MEM_RD
a_we = 1'b1;
end
end

OP_LDI: begin
a_next = data_in;
a_we = 1'b1;
end
default: begin
a_next = reg_a;
a_we = 1'b0;
end
endcase
end
end
wire take_branch = (ir == OP_JMP) ||
((ir == OP_JZ) && reg_z) ||
((ir == OP_JC) && reg_c);
// -------------------------------------------------------------------------
// Máquina de Estados Finitos Síncrona y Control Registrado de Memoria
// -------------------------------------------------------------------------
always @(posedge clk) begin
if (!rst_n) begin
pc <= 8'h00;
ir <= 4'h0;
mar_h <= 4'h0;
mar_l <= 4'h0;
reg_a <= 4'h0;
reg_b <= 4'h0;
ptr_h <= 4'h0;
gpio_out <= 4'h0;
gpio_ddr <= 4'h0; // GPIO[3:0] inicia en alta impedancia (entradas)
rom_we_en <= 1'b0; // EEPROM inicia protegida contra escritura
latched_hi <= 4'h0;
ale_valid <= 1'b0;
ale_r <= 1'b0;
ale_hold <= 1'b0;
wr_oe_r <= 1'b0;

wr_cs_r <= 1'b0;
reg_z <= 1'b0;
reg_c <= 1'b0;
state <= S0_FETCH_OP;
end else if (!wait_in) begin
if (need_ale || ale_hold) begin
// Secuencia registrada libre de glitches para el latch 74HC373:
// 1) Setup ADDR[7:4] -> 2) Pulso limpio ale_r=1 -> 3) Hold ADDR[7:4] con ale_r=0
if (!ale_hold) begin
ale_r <= 1'b1;
ale_hold <= 1'b1;
end else if (ale_r) begin
ale_r <= 1'b0;
end else begin
ale_hold <= 1'b0;
latched_hi <= target_addr[7:4];
ale_valid <= 1'b1;
end
end else begin
if (a_we) begin
reg_a <= a_next;
reg_z <= (a_next == 4'b0000);
end
case (state)
S0_FETCH_OP: begin
ir <= data_in;
pc <= pc + 8'd1;
state <= S1_DEC_EXEC;
end
S1_DEC_EXEC: begin
if (ir == OP_ADD || ir == OP_ADC || ir == OP_SUB) begin
reg_c <= alu_sum[4];
end else if (ir == OP_SHR) begin
reg_c <= reg_a[0];

end
if (ir == OP_MAB) begin
reg_b <= reg_a;
end else if ((ir == OP_OUT_STX) && (!data_in[3])) begin
case (data_in[1:0])
2'd0: gpio_out <= reg_a; // OUT 0: Datos GPIO
2'd1: gpio_ddr <= reg_a; // OUT 1: Dirección GPIO
2'd2: rom_we_en <= reg_a[0]; // OUT 2: Candado EEPROM
2'd3: ptr_h <= reg_a; // OUT 3: Puntero alto PTR_H
endcase
end
// Transición según tipo de instrucción
if (!ir[3]) begin
state <= S0_FETCH_OP; // 0x0..0x7: 1 nibble
end else if (ir == OP_INP_LDX) begin
pc <= pc + 8'd1;
if (data_in[3]) begin // LDX ([8][8]): lectura indirecta
mar_h <= ptr_h;
mar_l <= reg_b;
state <= S3_MEM_RD;
end else begin
state <= S0_FETCH_OP; // INP 0..4 completado
end
end else if (ir == OP_OUT_STX) begin
pc <= pc + 8'd1;
if (data_in[3]) begin // STX ([9][8]): escritura indirecta
mar_h <= ptr_h;
mar_l <= reg_b;
state <= S4_WR_ADDR;
end else begin
state <= S0_FETCH_OP; // OUT 0..3 completado
end
end else if (ir == OP_LDI) begin
pc <= pc + 8'd1;

state <= S0_FETCH_OP;
end else begin // 0xB..0xF: instrucciones de 3 nibbles  
mar_h <= data_in;
pc <= pc + 8'd1;
state <= S2_FETCH_LO;
end
end
S2_FETCH_LO: begin
if (ir == OP_LDA) begin
mar_l <= data_in;
pc <= pc + 8'd1;
state <= S3_MEM_RD;
end else if (ir == OP_STA) begin
mar_l <= data_in;
pc <= pc + 8'd1;
state <= S4_WR_ADDR;
end else begin
pc <= take_branch ? {mar_h, data_in} : (pc + 8'd1);
state <= S0_FETCH_OP;
end
end
S3_MEM_RD: begin
// reg_a y reg_z capturan DATA_IN mediante a_we
state <= S0_FETCH_OP;
end
// --- Secuencia Explícita y Registrada de Escritura en SRAM / EEPROM ---
S4_WR_ADDR: begin
// Página alta ya retenida en 74HC373; conduce DATA=reg_a y baja R/W#=0
wr_oe_r <= 1'b1;
wr_cs_r <= 1'b0;
state <= S5_WR_SETUP;
end

S5_WR_SETUP: begin
// Tras 1 ciclo completo de Setup, activa pulso en /RAM_CS o /ROM_CS
wr_cs_r <= wr_allowed;
state <= S6_WR_PULSE;
end
S6_WR_PULSE: begin
// Termina el pulso subiendo /CS=1 (captura el nibble en SRAM/EEPROM)
wr_cs_r <= 1'b0;
state <= S7_WR_HOLD;
end
S7_WR_HOLD: begin
// Tras 1 ciclo completo de Hold con /CS=1, libera R/W#=1 y DATA_OE=0
wr_oe_r <= 1'b0;
state <= S0_FETCH_OP;
end
endcase
end
end
end
// -------------------------------------------------------------------------
// Salidas Físicas hacia Pines de Tiny Tapeout (Cero contención y cero glitches)
// -------------------------------------------------------------------------
wire rd_active = mem_rd_req & ~need_ale & ~ale_hold & rst_n;
wire [3:0] addr_mux = (need_ale | ale_hold) ? target_addr[7:4] : target_addr[3:0];
wire ale_out = ale_r & rst_n;
wire rw_n = ~(wr_oe_r & rst_n);
// En lectura usa rd_active; en escritura usa exclusivamente el flip-flop wr_cs_r
wire rom_sel = mem_wr_state ? (wr_cs_r & ~mar_h[3] & rst_n) : (rd_active & ~target_addr[7]);
wire ram_sel = mem_wr_state ? (wr_cs_r & mar_h[3] & rst_n) : (rd_active & target_addr[7]);
wire rom_cs_n = ~rom_sel;

wire ram_cs_n = ~ram_sel;
assign uo_out = {rw_n, ram_cs_n, rom_cs_n, ale_out, addr_mux};
assign uio_out = {gpio_out, reg_a};
assign uio_oe = {gpio_ddr & {4{rst_n}}, {4{wr_oe_r & rst_n}}};
wire _unused = &{ena, 1'b0};
  
endmodule
