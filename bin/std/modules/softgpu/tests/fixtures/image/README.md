# Image fixtures

The known-answer tables in `tests/cases/functional/image.compressed.*.swg` are generated, not
written by hand. To regenerate them:

    pip install numpy Pillow texture2ddecoder astc-encoder-py
    python3 makeblocks.py <output-directory>

`makeblocks.py` writes one `blocks.<name>.txt` per table; paste each over the `const ...Blocks`
declaration of its test file. Random blocks are seeded, so the output is reproducible.

| Table | Reference decoder |
| --- | --- |
| BC1 to BC5, BC7 | Pillow (bcdec) |
| ETC2 RGB and RGBA | texture2ddecoder |
| BC6H | `bc6h_reference.py`, from the Direct3D 11.3 functional specification, checked against Pillow |
| ASTC 4x4 | astc-encoder-py (Arm astcenc 5.x), half-float output; sRGB through its sRGB profile |

`astctables.py <astc-encoder>/Source` prints the constant tables of `src/image/blockdecode.astc.swg`
from the sdist of astc-encoder-py 0.1.12.
