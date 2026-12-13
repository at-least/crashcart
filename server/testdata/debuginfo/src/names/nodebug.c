// compiled without -g: these functions are found only through the symbol table
volatile int nodebug_sink;

int nodebug_helper(int x) { return x * 11 + nodebug_sink; }

void nodebug_abort(void) {
  for (;;)
    nodebug_sink++;
}
