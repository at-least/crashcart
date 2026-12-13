// An object file's functions, all in one .text, so an offset in it names one place: its debug sections hold
// relocations, which the reader applies before it reads them.
static inline int square(int x) { return x * x; }

__attribute__((noinline)) int sum_of_squares(int a, int b) { return square(a) + square(b); }

__attribute__((noinline)) int cube(int x) { return square(x) * x; }

int relocated_entry(int x) { return sum_of_squares(x, x + 1) + cube(x); }
