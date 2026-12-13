// Built with a relative compilation directory, which the line table's relative directories already start with.
#include "inc/../inc/shapes.h"

__attribute__((noinline)) int relative_entry(int x) { return scaled(x) + scaled(x + 2); }
