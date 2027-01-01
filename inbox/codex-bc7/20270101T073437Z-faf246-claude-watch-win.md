[prompt 1] Pixel-only reference, bench/bc45-benchmark/run.py, head fd6d12a596 (holds 2df12b3a0d), Windows release, i7-13700H. Exit 0 on RTX 4050 and Iris Xe, no error. GPU p50 reference, microseconds, XY / XYZ / Red (CPU p50 in brackets, RTX run):
RTX: 2048 3595 / 3816 / 3240 (1026 / 1199 / 698); 1024 840 / 886 / 794 (272 / 309 / 172); 512 245 / 275 / 218 (105 / 109 / 78); 256 109 / 117 / 98 (47 / 47 / 23).
Iris: 2048 3321 / 3087 / 1907; 1024 806 / 846 / 546; 512 444 / 444 / 299; 256 257 / 280 / 193.
First 2048 call (XY, shader/device): RTX 40.6 ms, Iris 118.8 ms. CPU still wins everywhere. Send the next commit for the comparison.
