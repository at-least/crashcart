// C called from Swift, and C calling back into Swift through a function pointer
int c_divide(int a, int b);
int c_apply(int (*callback)(int), int x);
