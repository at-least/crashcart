// Code with line rows and no DW_TAG_subprogram: the symbol table names the function.
  .text
  .globl asm_add
  .type asm_add, %function
  .p2align 2
asm_add:
  add w0, w0, w1
  add w0, w0, #1
  ret
  .size asm_add, .-asm_add
