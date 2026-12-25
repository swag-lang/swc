#include <stdio.h>
#include <stdint.h>
#define KEYS 200000
typedef struct { uint32_t key, rank, left, right; } Node;
static Node nodes[KEYS + 1];
static uint32_t used;
static uint32_t seed = 12345;
static uint32_t next(void) { seed = seed * 1664525u + 1013904223u; return seed >> 8; }
static uint32_t insert(uint32_t at, uint32_t key) {
  if (!at) { nodes[++used] = (Node){key, next(), 0, 0}; return used; }
  Node *n = &nodes[at];
  if (key < n->key) {
    uint32_t l = insert(n->left, key); n->left = l;
    if (nodes[l].rank > n->rank) { n->left = nodes[l].right; nodes[l].right = at; return l; }
  } else if (key > n->key) {
    uint32_t r = insert(n->right, key); n->right = r;
    if (nodes[r].rank > n->rank) { n->right = nodes[r].left; nodes[r].left = at; return r; }
  }
  return at;
}
static uint32_t merge(uint32_t a, uint32_t b) {
  if (!a) return b;
  if (!b) return a;
  if (nodes[a].rank > nodes[b].rank) { nodes[a].right = merge(nodes[a].right, b); return a; }
  nodes[b].left = merge(a, nodes[b].left); return b;
}
static uint32_t erase(uint32_t at, uint32_t key) {
  if (!at) return 0;
  Node *n = &nodes[at];
  if (key == n->key) return merge(n->left, n->right);
  if (key < n->key) n->left = erase(n->left, key); else n->right = erase(n->right, key);
  return at;
}
static int has(uint32_t at, uint32_t key) {
  while (at && nodes[at].key != key) at = key < nodes[at].key ? nodes[at].left : nodes[at].right;
  return at != 0;
}
static uint64_t walk(uint32_t at, uint64_t h) { return at ? walk(nodes[at].right, walk(nodes[at].left, h) * 31 + nodes[at].key) : h; }
int main(void) {
  uint32_t root = 0; long found = 0;
  for (long i = 0; i < KEYS; i++) root = insert(root, next() % 400000);
  for (long i = 0; i < 1000000; i++) found += has(root, next() % 400000);
  for (long i = 0; i < KEYS; i++) root = erase(root, next() % 400000);
  printf("%u %ld %llu\n", used, found, (unsigned long long)walk(root, 0)); return 0;
}
