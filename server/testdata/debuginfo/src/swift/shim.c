#include "shim.h"

volatile int c_sink;

int c_divide(int a, int b) {
  c_sink = a;
  return a / b;
}

int c_apply(int (*callback)(int), int x) {
  c_sink = x;
  return callback(x) + 1;
}
