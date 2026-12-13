// C++ names for the demangler and an inline chain; std is declared here so the
// file builds with no C++ library (the ELF build links nothing). STD_NS is
// __1 (Apple libc++) or __ndk1 (Android NDK libc++).
#define NOINLINE __attribute__((noinline))
#define INLINE __attribute__((always_inline)) inline

namespace std {
inline namespace STD_NS {
template <class C> struct char_traits {};
template <class T> struct allocator {};
template <class C, class T = char_traits<C>, class A = allocator<C>> struct basic_string {
  const C *data;
  unsigned long size;
};
typedef basic_string<char> string;
template <class T, class A = allocator<T>> struct vector {
  T *begin;
  T *end;
};
template <class K, class V> struct pair {
  K first;
  V second;
};
} // namespace STD_NS
} // namespace std

extern "C" int nodebug_helper(int x);
extern "C" [[noreturn]] void nodebug_abort(void);

volatile int sink;

namespace app {

struct Widget {
  int v;
  NOINLINE Widget(int v);
  NOINLINE virtual ~Widget();
  NOINLINE int get() const;
  NOINLINE Widget &operator+=(const Widget &other);
  NOINLINE bool operator==(const Widget &other) const;
  NOINLINE static int count();
  NOINLINE virtual void draw();
};

Widget::Widget(int v) : v(v) { sink = v; }
Widget::~Widget() { sink = 0; }
int Widget::get() const { return v + sink; }
Widget &Widget::operator+=(const Widget &other) {
  v += other.v;
  return *this;
}
bool Widget::operator==(const Widget &other) const { return v == other.v + sink; }
int Widget::count() { return sink * 2; }
void Widget::draw() { sink = v * 3; }

template <typename T> NOINLINE T twice(T v) { return v + v + (T)sink; }

template <typename... Ts> NOINLINE int count_args(Ts...) { return sizeof...(Ts) + sink; }

template <class T> struct Box {
  T value;
  NOINLINE T unwrap() const { return value; }
};

NOINLINE unsigned long take_string(const std::string &s, std::vector<int> *v) {
  return s.size + (unsigned long)(v->end - v->begin);
}

NOINLINE std::pair<int, long> make_pair(int a, long b) { return {a + sink, b}; }

NOINLINE int apply(int (*fn)(int), int x) { return fn(x) + sink; }

namespace {
NOINLINE int hidden(int x) { return x * 7 + sink; }
} // namespace

NOINLINE int with_lambda(int x) {
  auto f = [x](int y) NOINLINE { return x * y + sink; };
  return f(3);
}

NOINLINE unsigned long long wide(unsigned char a, signed char b, wchar_t c, char16_t d, float e, double f,
                                 long double g) {
  return a + b + c + d + (unsigned long long)(e + f + g) + sink;
}

INLINE int leaf(int x) {
  sink = x;
  return x * 5 + sink;
}

INLINE int middle(int x) { return leaf(x + 1) * 3 + sink; }

NOINLINE int outer(int x) { return middle(x) + 1; }

// the call to a noreturn function is the last instruction: the return
// address is the next function's first byte
__attribute__((disable_tail_calls)) NOINLINE void ends_in_call() { nodebug_abort(); }

NOINLINE int after_ends_in_call(int x) { return x + sink; }

} // namespace app

static NOINLINE int file_static(int x) { return app::hidden(x) + 1; }

extern "C" NOINLINE int c_entry(int x) {
  app::Widget w(x);
  app::Widget other(2);
  w += other;
  w.draw();
  int total = w.get() + (w == other) + app::Widget::count();
  total += app::twice(x) + (int)app::twice(1.5) + app::count_args(1, 'c', 2.0);
  app::Box<long> box{x};
  total += (int)box.unwrap();
  std::string s{"abc", 3};
  std::vector<int> v{nullptr, nullptr};
  total += (int)app::take_string(s, &v) + app::make_pair(x, 2).first;
  total += app::apply(file_static, x) + app::with_lambda(x);
  total += (int)app::wide(1, 2, L'c', u'd', 1.0f, 2.0, 3.0L);
  total += app::outer(x) + app::after_ends_in_call(x) + nodebug_helper(x);
  if (total == 12345)
    app::ends_in_call();
  return total;
}
