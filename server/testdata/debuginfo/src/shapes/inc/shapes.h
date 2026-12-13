// Reached through a directory holding "..", which the line table keeps.
static inline __attribute__((always_inline)) int scaled(int x) {
  int y = x * 5;
  return y + 1;
}
