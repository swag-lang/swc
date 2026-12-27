# GPU compute and reflection fixtures

- `fill.spvasm` writes `index * scale + bias` into a storage buffer. It uses a
  12-byte push-constant block and a 64-wide workgroup.
- `resources.spvasm` declares sampler and image resources, uniform and storage
  buffers, a runtime-sized array of sampled images, and a push-constant block at
  byte 16.

The tests load `fill.spv` and `resources.spv`. From this directory, verify or update
either binary with the shared [fixture assembler](../spirv/README.md).

```sh
python3 ../assemble.py fill.spvasm resources.spvasm
python3 ../assemble.py --write fill.spvasm resources.spvasm
```
