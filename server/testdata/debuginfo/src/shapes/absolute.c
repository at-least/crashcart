// Built with an absolute compilation directory and an absolute include directory holding "..".
#include "shapes.h"

__attribute__((noinline)) int absolute_entry(int x) { return scaled(x) - scaled(x - 3); }
