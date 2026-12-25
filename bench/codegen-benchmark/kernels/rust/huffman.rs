const N: usize = 8_000_000;
#[derive(Clone, Copy)] struct Node { weight: u32, zero: i32, one: i32 }
fn next(seed: &mut u32) -> u32 { *seed = seed.wrapping_mul(1664525).wrapping_add(1013904223); *seed >> 8 }
fn plant(text: &[u8], nodes: &mut [Node]) -> i32 {
  let mut live = [0i32; 256]; let (mut count, mut used) = (0usize, 256usize);
  for c in text { nodes[*c as usize].weight += 1; }
  for i in 0..256 { if nodes[i].weight != 0 { live[count] = i as i32; count += 1; } }
  while count > 1 {
    let mut pair = [0i32; 2];
    for k in 0..2 {
      let mut least = 0;
      for i in 1..count { if nodes[live[i] as usize].weight < nodes[live[least] as usize].weight { least = i; } }
      pair[k] = live[least]; count -= 1; live[least] = live[count];
    }
    nodes[used] = Node { weight: nodes[pair[0] as usize].weight + nodes[pair[1] as usize].weight, zero: pair[0], one: pair[1] }; live[count] = used as i32; count += 1; used += 1;
  }
  live[0]
}
fn name(nodes: &[Node], codes: &mut [u64], sizes: &mut [u32], at: i32, code: u64, size: u32) {
  let n = nodes[at as usize];
  if n.zero < 0 { codes[at as usize] = code; sizes[at as usize] = size; return; }
  name(nodes, codes, sizes, n.zero, code, size + 1); name(nodes, codes, sizes, n.one, code | 1u64 << size, size + 1);
}
fn encode(text: &[u8], packed: &mut [u8], codes: &[u64], sizes: &[u32]) -> usize {
  let (mut bits, mut held, mut o) = (0u64, 0u32, 0usize);
  for c in text {
    bits |= codes[*c as usize] << held; held += sizes[*c as usize];
    while held >= 8 { packed[o] = bits as u8; o += 1; bits >>= 8; held -= 8; }
  }
  if held != 0 { packed[o] = bits as u8; o += 1; }
  o
}
fn decode(packed: &[u8], back: &mut [u8], nodes: &[Node], root: i32) {
  let mut bit = 0usize;
  for b in back.iter_mut() {
    let mut at = root;
    while nodes[at as usize].zero >= 0 { at = if packed[bit >> 3] >> (bit & 7) & 1 != 0 { nodes[at as usize].one } else { nodes[at as usize].zero }; bit += 1; }
    *b = at as u8;
  }
}
fn main() {
  let mut text = vec![0u8; N]; let mut packed = vec![0u8; N + 8]; let mut back = vec![0u8; N]; let mut seed = 12345u32;
  let mut nodes = vec![Node { weight: 0, zero: -1, one: -1 }; 511]; let mut codes = vec![0u64; 256]; let mut sizes = vec![0u32; 256];
  for c in text.iter_mut() { let v = next(&mut seed) % 256; *c = (v * (next(&mut seed) % 256) * v >> 16) as u8; }
  let root = plant(&text, &mut nodes); name(&nodes, &mut codes, &mut sizes, root, 0, 0);
  let size = encode(&text, &mut packed, &codes, &sizes); decode(&packed, &mut back, &nodes, root);
  let mut h = 2166136261u32; for b in &packed[..size] { h = (h ^ *b as u32).wrapping_mul(16777619); }
  println!("{} {} {}", size, h, (text == back) as i32);
}
