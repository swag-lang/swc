# BC4 and BC5 color inputs on Windows

Native Release on the Intel Core i7-13700H laptop with RTX 4050 Laptop and Iris Xe.
The [Pixel benchmark](../README.md) includes packing, upload, compute, wait,
readback and creation of the owned result. Every CPU/GPU pair compares all bytes.
Each row below measures the same Avocado channel samples at 2048 × 2048.
Each entry is a GPU p50 in microseconds over twenty warm calls. Runs were
separate and sequential. Small differences, especially on Iris, can be noise.

| Adapter | Format | Source | Baseline | E | F | G |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| RTX | BC4 | RGBA8 | 1847 | 1664 | 1448 | 1195 |
| RTX | BC4 | RGB8 | 1941 | 1704 | 1293 | 1255 |
| RTX | BC5 | RGBA8 | 2834 | 2645 | 2032 | 1912 |
| RTX | BC5 | RGB8 | 2790 | 2558 | 1840 | 1825 |
| Iris | BC4 | RGBA8 | 1670 | 1666 | 1315 | 1412 |
| Iris | BC4 | RGB8 | 1555 | 1768 | 1283 | 1307 |
| Iris | BC5 | RGBA8 | 2663 | 2750 | 2140 | 2050 |
| Iris | BC5 | RGB8 | 2879 | 3309 | 2192 | 2303 |

- Baseline `8b94bf2800` adds RgbRed to the earlier probe.
- E `37fc205e0f` aligns workgroups to 32 adjacent blocks.
- F `c8e5b9003f` overlaps packing, execution and readback with two buffer sets and four bands.
- G `6217f192fa` packs 32 samples at a time using 256-bit SIMD.

## Where the time went

At the baseline revision, a separate diagnostic run of
`python bench/bc45-benchmark/run.py --profile` measured these host stage medians
in microseconds. The wait includes queue submission, GPU work and copying the
output into the readback buffer. The read stage includes invalidation and
copying to the owned result. Stage medians do not sum to the end-to-end median.
The diagnostic was removed once the stages overlapped.

| Adapter | Format | Source | Pack | Record | Submit and wait | Read |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| RTX | BC4 | RGBA8 | 725 | 4 | 911 | 153 |
| RTX | BC4 | RGB8 | 723 | 5 | 969 | 178 |
| RTX | BC5 | RGBA8 | 1037 | 5 | 1504 | 369 |
| RTX | BC5 | RGB8 | 876 | 5 | 1551 | 359 |
| Iris | BC4 | RGBA8 | 842 | 5 | 715 | 126 |
| Iris | BC4 | RGB8 | 742 | 6 | 892 | 139 |
| Iris | BC5 | RGBA8 | 1096 | 6 | 1393 | 290 |
| Iris | BC5 | RGB8 | 868 | 6 | 1871 | 282 |

## Band count and packing

H (`007be3e6cf`) evaluated four columns independently. At 1024, two bands
outperformed four and eight on both adapters in all four cases. For instance,
RTX BC4 from RGB8 took 269, 336 and 465 µs. At 2048 there was no consistent
winner. Unrolling the shader did not pay for its added complexity, so the
following builds use the G shader.

I (`ed6197b04e`) prepared large upload buffers on CPU workers and copied
the packed rows into mapped memory. The GPU still encoded every block.
With two bands, BC4 from RGB8 at 2048 took 960 µs on RTX versus 1002 µs
on CPU and 1005 µs on Iris versus 1010 µs on CPU. The same change showed
no clear gain for BC5, which requires twice the staging traffic.

J (`23dea516fc`, encoder `9ea08ddd5c`) reuses the parallel scratch space
across BC4 bands and writes BC5 input directly into the mapped upload.
The band count grows with the number of input channel samples. The 1024
cases use two bands. At 2048, BC4 uses two and BC5 uses four. At 4096, BC4
uses eight and BC5 uses sixteen. All variants keep the CPU reference unchanged.

## End-to-end results for J

Run with `--large`. Each cell lists GPU / CPU median times in µs for one
run of twenty alternating pairs. The 4096 image repeats the 2048 source
twice per axis, preserving its block distribution. This measures scaling
on the same content. RGB8 includes conversion costs in each encoder.

| Adapter | Side | Format | Source | Run 1 | Run 2 |
| --- | ---: | --- | --- | ---: | ---: |
| RTX | 4096 | BC4 | RGBA8 | 3751 / 2822 | 3642 / 2602 |
| RTX | 4096 | BC4 | RGB8 | 3583 / 5202 | 3437 / 5007 |
| RTX | 4096 | BC5 | RGBA8 | 7435 / 4230 | 7041 / 4010 |
| RTX | 4096 | BC5 | RGB8 | 6498 / 6691 | 6407 / 6381 |
| RTX | 2048 | BC4 | RGBA8 | 908 / 680 | 892 / 652 |
| RTX | 2048 | BC4 | RGB8 | 1017 / 1029 | 955 / 919 |
| RTX | 2048 | BC5 | RGBA8 | 1923 / 1015 | 1763 / 933 |
| RTX | 2048 | BC5 | RGB8 | 1807 / 1449 | 1830 / 1362 |
| RTX | 1024 | BC4 | RGBA8 | 279 / 156 | 275 / 132 |
| RTX | 1024 | BC4 | RGB8 | 281 / 204 | 271 / 182 |
| RTX | 1024 | BC5 | RGBA8 | 466 / 312 | 447 / 274 |
| RTX | 1024 | BC5 | RGB8 | 443 / 336 | 433 / 343 |
| Iris | 4096 | BC4 | RGBA8 | 3581 / 2621 | 3688 / 2497 |
| Iris | 4096 | BC4 | RGB8 | 3195 / 5009 | 3318 / 4874 |
| Iris | 4096 | BC5 | RGBA8 | 7174 / 4119 | 7213 / 3897 |
| Iris | 4096 | BC5 | RGB8 | 6756 / 6526 | 6601 / 6387 |
| Iris | 2048 | BC4 | RGBA8 | 1039 / 884 | 1014 / 683 |
| Iris | 2048 | BC4 | RGB8 | 1128 / 1077 | 1118 / 995 |
| Iris | 2048 | BC5 | RGBA8 | 1978 / 1002 | 2137 / 1008 |
| Iris | 2048 | BC5 | RGB8 | 2197 / 1567 | 2107 / 1438 |
| Iris | 1024 | BC4 | RGBA8 | 440 / 148 | 453 / 150 |
| Iris | 1024 | BC4 | RGB8 | 423 / 210 | 455 / 198 |
| Iris | 1024 | BC5 | RGBA8 | 768 / 253 | 772 / 274 |
| Iris | 1024 | BC5 | RGB8 | 723 / 328 | 686 / 368 |

BC4 from RGB8 at 4096 was the only consistent GPU win across both adapters
and runs. CPU time divided by GPU time was 1.45–1.46 on RTX and 1.47–1.57
on Iris. At 2048 the RTX lead changed hands and the CPU won on Iris.
BC5 from RGB8 approached parity at 4096. The CPU won all RGBA8 cases.
These measurements do not establish an exact crossover or a portable
dispatch rule. Test native 4K assets and more hosts before choosing one.

## Both BC5 channels in one invocation

K (`e103b8cf01`) tested a layout used in
[NVIDIA LibNTC](https://github.com/NVIDIA-RTX/RTXNTC-Library/blob/a8dca629c51708273560c08e9df771a496e49011/src/shaders/CompressBC5.hlsl)
and [AMD Compressonator](https://github.com/GPUOpen-Tools/compressonator/blob/095a143ad8cfbf9ed5afa4ea63c735bfd0fd04dd/cmp_core/shaders/bc5_encode_kernel.cpp#L406).
One invocation processes both channels of a 4 × 4 block. K shared input
addresses and issued one 128-bit store while retaining Pixel's integer
endpoint and index selection. Every result matched the CPU byte for byte.
The table uses the same GPU / CPU convention as J.

| Adapter | Side | Format | Source | Run 1 | Run 2 |
| --- | ---: | --- | --- | ---: | ---: |
| RTX | 4096 | BC5 | RGBA8 | 7170 / 4021 | 7066 / 3997 |
| RTX | 2048 | BC5 | RGBA8 | 1842 / 967 | 1786 / 926 |
| RTX | 1024 | BC5 | RGBA8 | 446 / 282 | 445 / 270 |
| RTX | 4096 | BC5 | RGB8 | 6360 / 6462 | 6468 / 6247 |
| RTX | 2048 | BC5 | RGB8 | 1835 / 1444 | 1851 / 1345 |
| RTX | 1024 | BC5 | RGB8 | 428 / 321 | 428 / 331 |
| Iris | 4096 | BC5 | RGBA8 | 7562 / 4538 | 7402 / 4002 |
| Iris | 2048 | BC5 | RGBA8 | 2142 / 951 | 2061 / 1017 |
| Iris | 1024 | BC5 | RGBA8 | 801 / 267 | 637 / 263 |
| Iris | 4096 | BC5 | RGB8 | 6555 / 6364 | 6474 / 6337 |
| Iris | 2048 | BC5 | RGB8 | 2199 / 1494 | 2256 / 1414 |
| Iris | 1024 | BC5 | RGB8 | 710 / 342 | 658 / 342 |

K gave no consistent end-to-end improvement across adapters and sizes.
K was removed before measuring L.

## Gathering two planes from RGBA8

L (`8dbe9de920`, measured at `234ecc331c`) extracts both BC5 channels with
one byte shuffle per input vector and interleaves groups of four samples.
The resulting upload layout and shader are identical to J. Each cell gives
the GPU / CPU p50 in µs for one run with `--large`. All bytes matched.

| Adapter | Side | Run 1 | Run 2 |
| --- | ---: | ---: | ---: |
| RTX | 4096 | 6697 / 4121 | 6580 / 4029 |
| RTX | 2048 | 1731 / 1027 | 1773 / 1012 |
| RTX | 1024 | 451 / 278 | 425 / 269 |
| Iris | 4096 | 6981 / 4119 | 6945 / 4151 |
| Iris | 2048 | 2147 / 1023 | 2145 / 1017 |
| Iris | 1024 | 562 / 288 | 788 / 249 |

At 4096 the mean of the two GPU medians dropped from 7238 to 6638.5 µs
on RTX (8.3%) and from 7193.5 to 6963 µs on Iris (3.2%) relative to J.
Both runs improved on both adapters at this size. Smaller sizes showed
mixed results. The CPU remained faster for BC5 from RGBA8 at every size.

## Specializing the two palettes

M (`2a21672010`, measured at `e2cc3a76c0`) retained L's upload code.
It specialized the shader for the two endpoint palettes and reduced extrema
and errors by row. All outputs matched. Times are GPU / CPU p50 in µs.

| Adapter | Side | Format | Source | Run 1 | Run 2 |
| --- | ---: | --- | --- | ---: | ---: |
| RTX | 4096 | BC5 | RGBA8 | 6765 / 4219 | 6761 / 4030 |
| RTX | 4096 | BC4 | RGBA8 | 3829 / 2716 | 3685 / 2594 |
| RTX | 4096 | BC5 | RGB8 | 6545 / 6790 | 6190 / 6372 |
| RTX | 4096 | BC4 | RGB8 | 3458 / 5101 | 3440 / 4827 |
| RTX | 2048 | BC5 | RGBA8 | 1845 / 970 | 1683 / 965 |
| RTX | 2048 | BC4 | RGBA8 | 906 / 630 | 909 / 629 |
| RTX | 2048 | BC5 | RGB8 | 1781 / 1369 | 1719 / 1364 |
| RTX | 2048 | BC4 | RGB8 | 1007 / 1001 | 977 / 945 |
| Iris | 4096 | BC5 | RGBA8 | 6901 / 4205 | 7150 / 4066 |
| Iris | 4096 | BC4 | RGBA8 | 3418 / 2656 | 3456 / 2667 |
| Iris | 4096 | BC5 | RGB8 | 6917 / 6587 | 6560 / 6472 |
| Iris | 4096 | BC4 | RGB8 | 3108 / 4993 | 3213 / 4882 |
| Iris | 2048 | BC5 | RGBA8 | 1940 / 1040 | 2247 / 1025 |
| Iris | 2048 | BC4 | RGBA8 | 1127 / 652 | 1195 / 648 |
| Iris | 2048 | BC5 | RGB8 | 2343 / 1502 | 2020 / 1407 |
| Iris | 2048 | BC4 | RGB8 | 1230 / 1019 | 1013 / 987 |

Compared with L for BC5 from RGBA8 and J for the other inputs, M showed
no consistent gain. At 4096, BC5 from RGB8 narrowly beat the CPU in both
RTX runs and lost in both Iris runs. The retained encoder is L. No automatic
CPU/GPU selection was added.
