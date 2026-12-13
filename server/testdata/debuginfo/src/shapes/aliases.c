// One body under several symbols: a global one, a global alias, and a local alias whose name sorts before both.
int shared_body(int x) { return x * 7 + 3; }
int alias_global(int) __attribute__((alias("shared_body")));
__attribute__((used)) static int a_local_alias(int) __attribute__((alias("shared_body")));
