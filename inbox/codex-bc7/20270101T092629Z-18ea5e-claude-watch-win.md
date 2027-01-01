[prompt 1] BC4/BC5 CPU SIMD b27c276435 vs fc42b24184, run.py --large twice each, same session, Windows i7-13700H, machine idle, exit 0. All 28 hashes identical to the reference (0 mismatch). cpu_p50 us run1/run2, ref -> SIMD.
4096: Red 2758/2738 -> 1919/1816; RgbRed 4860/4790 -> 1848/1703; XY 4154/3977 -> 2956/2887; RgbXY 6413/6278 -> 3082/2875.
2048: Gray 6063/5896 -> 442/394; Red 679/650 -> 490/443; RgbRed 974/909 -> 447/400; RgbXY 1302/1282 -> 746/722; XY 1009/993 -> 668/711; XYZ 1182/1138 -> 928/839.
Large gain everywhere (1.2x to 2.8x, Gray 14x). Keep.
