#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define M 31
#define MOST 200000
typedef struct Node { int32_t count, leaf; uint32_t keys[M], values[M]; struct Node *kids[M + 1]; } Node;
static Node nodes[MOST];
static int32_t made;
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525 + 1013904223; return seed >> 8; }
static Node *make(int32_t leaf) { Node *n = &nodes[made++]; n->leaf = leaf; return n; }
static int32_t place(const Node *n, uint32_t key) {
  int32_t low = 0, high = n->count;
  while (low < high) { int32_t mid = (low + high) / 2; if (n->keys[mid] < key) low = mid + 1; else high = mid; }
  return low;
}
static void split(Node *n, int32_t at) {
  Node *left = n->kids[at], *right = make(left->leaf);
  int32_t half = M / 2;
  right->count = M - half - 1;
  for (int32_t i = 0; i < right->count; i++) { right->keys[i] = left->keys[half + 1 + i]; right->values[i] = left->values[half + 1 + i]; }
  if (!left->leaf) for (int32_t i = 0; i <= right->count; i++) right->kids[i] = left->kids[half + 1 + i];
  left->count = half;
  for (int32_t i = n->count; i > at; i--) { n->keys[i] = n->keys[i - 1]; n->values[i] = n->values[i - 1]; n->kids[i + 1] = n->kids[i]; }
  n->keys[at] = left->keys[half]; n->values[at] = left->values[half]; n->kids[at + 1] = right; n->count++;
}
static void insert(Node **root, uint32_t key, uint32_t value) {
  if ((*root)->count == M) { Node *top = make(0); top->kids[0] = *root; *root = top; split(top, 0); }
  Node *n = *root;
  for (;;) {
    int32_t at = place(n, key);
    if (at < n->count && n->keys[at] == key) { n->values[at] += value; return; }
    if (n->leaf) {
      for (int32_t i = n->count; i > at; i--) { n->keys[i] = n->keys[i - 1]; n->values[i] = n->values[i - 1]; }
      n->keys[at] = key; n->values[at] = value; n->count++;
      return;
    }
    if (n->kids[at]->count == M) {
      split(n, at);
      if (n->keys[at] == key) { n->values[at] += value; return; }
      if (n->keys[at] < key) at++;
    }
    n = n->kids[at];
  }
}
static const uint32_t *find(const Node *n, uint32_t key) {
  for (;;) {
    int32_t at = place(n, key);
    if (at < n->count && n->keys[at] == key) return &n->values[at];
    if (n->leaf) return 0;
    n = n->kids[at];
  }
}
static uint64_t walk(const Node *n, uint64_t sum) {
  for (int32_t i = 0; i < n->count; i++) {
    if (!n->leaf) sum = walk(n->kids[i], sum);
    sum = sum * 31 + (n->keys[i] ^ n->values[i]);
  }
  return n->leaf ? sum : walk(n->kids[n->count], sum);
}
int main(void) {
  Node *root = make(1);
  for (uint32_t i = 0; i < 1000000; i++) insert(&root, next() % 2000000, i);
  uint64_t found = 0, sum = 0;
  for (int i = 0; i < 1000000; i++) { const uint32_t *v = find(root, next() % 2000000); if (v) { found++; sum += *v; } }
  for (int i = 0; i < 10; i++) sum = walk(root, sum);
  printf("%d %llu %llu\n", made, (unsigned long long)found, (unsigned long long)sum);
}
