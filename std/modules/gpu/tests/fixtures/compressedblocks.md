# Compressed texture fixtures

The DDS, KTX and ASTC files contain stacks of 4×4 compressed blocks. Each
texture is four pixels wide and has one block per four rows. The matching
`bin/<name>.bin` contains the reference texels for the blocks in order.

| Fixture name | Reference data per block |
| --- | --- |
| bc1, bc2, bc3, bc4, bc5, bc7, etc2rgb, etc2rgba | 16 RGBA8 texels |
| bc6hu, bc6hs, astc | 16 RGBA texels, each channel a little-endian half-float |
| astcsrgb | 16 RGB8 texels |

The linear and sRGB ASTC tests both read `astc/astc.astc`.
The sRGB test compares against `bin/astcsrgb.bin`.

BC1–BC5 and BC7 reference texels came from Pillow's bcdec decoder. ETC2
reference texels came from texture2ddecoder. ASTC reference texels came from
Arm astcenc through astc-encoder-py. BC6H reference texels came from an
implementation of the Direct3D 11 functional specification checked against
Pillow. Tests read the versioned textures and reference bytes directly.
