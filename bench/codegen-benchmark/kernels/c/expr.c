#include <stdint.h>
#include <stdio.h>
#define Most 4096
typedef enum { Number, X, Y, Add, Sub, Mul, Less, If, Negate } Kind;
typedef struct Node { Kind kind; int64_t value; const struct Node *a, *b, *c; } Node;
static Node nodes[Most];
static int made;
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static const Node *tree(int depth) {
  Node *n = &nodes[made++];
  uint32_t pick = next() % 16;
  if (depth == 0) { n->kind = pick < 6 ? X : pick < 11 ? Y : Number; n->value = (int64_t)(next() % 100) - 50; return n; }
  n->kind = pick < 5 ? Add : pick < 8 ? Sub : pick < 11 ? Mul : pick < 13 ? If : pick < 14 ? Negate : Less;
  n->a = tree(depth - 1);
  if (n->kind != Negate) n->b = tree(depth - 1);
  if (n->kind == If) n->c = tree(depth - 1);
  return n;
}
static int64_t eval(const Node *n, int64_t x, int64_t y) {
  switch (n->kind) {
  case Number: return n->value;
  case X: return x;
  case Y: return y;
  case Add: return eval(n->a, x, y) + eval(n->b, x, y);
  case Sub: return eval(n->a, x, y) - eval(n->b, x, y);
  case Mul: return (eval(n->a, x, y) * eval(n->b, x, y)) % 1000003;
  case Less: return eval(n->a, x, y) < eval(n->b, x, y);
  case If: return eval(n->a, x, y) > 0 ? eval(n->b, x, y) : eval(n->c, x, y);
  case Negate: return -eval(n->a, x, y);
  }
  return 0;
}
int main(void) {
  const Node *root = tree(7);
  uint64_t sum = 0;
  for (int64_t y = 0; y < 600; y++) for (int64_t x = 0; x < 600; x++) sum = sum * 31 + (uint64_t)eval(root, x - 300, y - 300);
  printf("%d %llu\n", made, (unsigned long long)sum);
}
