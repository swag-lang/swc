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
RTX runs and lost in both Iris runs. The next experiments start from L. No automatic
CPU/GPU selection was added.

## Overlapping host work with transfers

N (`26a898de9b`, measured at `099b0e040c`) packs each new band into one
reusable host buffer. After two submissions, workers pack the next input
while the calling thread waits for the older slot and copies its result.
O (`96e10beaff`, measured at `2b099c8e52`) alternates two host buffers to
start packing one band earlier, during upload and submission. Only the
calling thread accesses Vulkan mappings. Both versions use the same GPU
shader and verify every output byte against the CPU.

Each cell is GPU / CPU p50 in µs for one run with `--large`.

| Adapter | Side | Format | Source | N run 1 | N run 2 | O run 1 | O run 2 |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: |
| Iris | 2048 | BC4 | RGB8 | 1047 / 1272 | 1194 / 938 | 1096 / 1009 | 1492 / 973 |
| Iris | 2048 | BC4 | RGBA8 | 1102 / 858 | 847 / 753 | 1256 / 679 | 1122 / 677 |
| Iris | 2048 | BC5 | RGB8 | 2352 / 1707 | 2789 / 1428 | 2198 / 1401 | 2490 / 1503 |
| Iris | 2048 | BC5 | RGBA8 | 2434 / 1120 | 2319 / 1011 | 2710 / 1009 | 2061 / 1022 |
| Iris | 4096 | BC4 | RGB8 | 3278 / 5497 | 2960 / 4928 | 3537 / 4986 | 3159 / 4935 |
| Iris | 4096 | BC4 | RGBA8 | 3295 / 2778 | 3200 / 2710 | 3220 / 2660 | 3465 / 2582 |
| Iris | 4096 | BC5 | RGB8 | 5695 / 6774 | 6224 / 6453 | 6780 / 6320 | 6134 / 6383 |
| Iris | 4096 | BC5 | RGBA8 | 6150 / 4132 | 5745 / 3927 | 6124 / 3986 | 6486 / 3922 |
| RTX | 2048 | BC4 | RGB8 | 962 / 958 | 1128 / 979 | 1106 / 1174 | 1076 / 975 |
| RTX | 2048 | BC4 | RGBA8 | 910 / 625 | 1054 / 621 | 961 / 644 | 993 / 667 |
| RTX | 2048 | BC5 | RGB8 | 1543 / 1341 | 1839 / 1335 | 1631 / 1508 | 1700 / 1371 |
| RTX | 2048 | BC5 | RGBA8 | 1462 / 950 | 1837 / 983 | 1625 / 999 | 1665 / 1029 |
| RTX | 4096 | BC4 | RGB8 | 3044 / 4973 | 3514 / 4899 | 3397 / 4938 | 3361 / 5034 |
| RTX | 4096 | BC4 | RGBA8 | 3484 / 2733 | 3625 / 2684 | 3448 / 2654 | 3579 / 2598 |
| RTX | 4096 | BC5 | RGB8 | 5279 / 6311 | 6335 / 6284 | 5410 / 6449 | 5580 / 6580 |
| RTX | 4096 | BC5 | RGBA8 | 5397 / 3947 | 6434 / 4051 | 5686 / 4089 | 5494 / 4006 |

At 4096, BC5 from RGB8 won three of four comparisons for each variant.
The losses occurred on different adapters. BC4 from RGB8 won every time.
Neither format beat the CPU from RGBA8. O used twice the staging capacity
without a consistent advantage over N. At 2048 the extra copying hurt BC5
on Iris, so P uses direct SIMD upload for BC5 runs of up to four bands.

## Band count with one staging buffer

P (`ca9906a8a2`, measured at `8d122055ec`) keeps N's overlapping readback
with one reusable buffer on long runs. In the 4096 sweep below, each cell
is one GPU / CPU p50 in µs. Every comparison passed. Reproduce with
`python bench/bc45-benchmark/run.py --large --bands 6 8 12 16`.

| Adapter | Format | Source | 6 bands | 8 bands | 12 bands | 16 bands |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| RTX | BC5 | RGBA8 | 5837 / 4004 | 5749 / 3968 | 5479 / 4270 | 5592 / 4193 |
| RTX | BC4 | RGBA8 | 3334 / 2615 | 3366 / 2661 | 3315 / 2862 | 3529 / 2780 |
| RTX | BC5 | RGB8 | 5813 / 6504 | 5726 / 6549 | 5251 / 6559 | 5418 / 6544 |
| RTX | BC4 | RGB8 | 3176 / 4948 | 3078 / 4876 | 3199 / 5073 | 3422 / 4892 |
| Iris | BC5 | RGBA8 | 6339 / 4066 | 6642 / 4095 | 6083 / 4152 | 5857 / 4247 |
| Iris | BC4 | RGBA8 | 3348 / 2635 | 3092 / 2815 | 3180 / 2719 | 3648 / 2822 |
| Iris | BC5 | RGB8 | 6834 / 6510 | 6464 / 6528 | 6720 / 6658 | 5836 / 6527 |
| Iris | BC4 | RGB8 | 2956 / 4948 | 2840 / 5014 | 3037 / 4979 | 3443 / 5055 |

Keep the sample-based defaults of eight bands for BC4 and sixteen for BC5
at 4096. Twelve bands gave the lowest BC5 times on RTX and sixteen on Iris.
BC4 was slowest at sixteen bands on both adapters. A single sweep cannot
establish a device-specific optimum.

## Confirmation with automatic band selection

Two more runs per adapter at `aacdb9118c` with `--large` and no override
confirmed byte equality and zero device state mismatches. Each pair below
is GPU / CPU p50 in µs including the host work and transfers.

| Adapter | Side | Format | Source | Run 1 | Run 2 |
| --- | ---: | --- | --- | ---: | ---: |
| Iris | 2048 | BC4 | RGB8 | 1025 / 993 | 1038 / 1017 |
| Iris | 2048 | BC4 | RGBA8 | 1152 / 670 | 1117 / 644 |
| Iris | 2048 | BC5 | RGB8 | 2373 / 1480 | 2179 / 1404 |
| Iris | 2048 | BC5 | RGBA8 | 2150 / 1065 | 1882 / 1030 |
| Iris | 4096 | BC4 | RGB8 | 2959 / 5073 | 2946 / 4953 |
| Iris | 4096 | BC4 | RGBA8 | 3201 / 2665 | 3211 / 2656 |
| Iris | 4096 | BC5 | RGB8 | 5761 / 6439 | 5827 / 6476 |
| Iris | 4096 | BC5 | RGBA8 | 6118 / 3963 | 6093 / 4019 |
| RTX | 2048 | BC4 | RGB8 | 989 / 1005 | 984 / 968 |
| RTX | 2048 | BC4 | RGBA8 | 895 / 620 | 892 / 627 |
| RTX | 2048 | BC5 | RGB8 | 1922 / 1511 | 1786 / 1329 |
| RTX | 2048 | BC5 | RGBA8 | 1743 / 973 | 1731 / 954 |
| RTX | 4096 | BC4 | RGB8 | 3003 / 4859 | 3113 / 5247 |
| RTX | 4096 | BC4 | RGBA8 | 3326 / 2600 | 3458 / 2666 |
| RTX | 4096 | BC5 | RGB8 | 5042 / 6386 | 5191 / 6421 |
| RTX | 4096 | BC5 | RGBA8 | 5359 / 3960 | 5569 / 3947 |

For tiled 4096 RGB8, the ratio of CPU time to GPU time was 1.62–1.69
on RTX and 1.68–1.71 on Iris for BC4. For BC5 it was 1.24–1.27 on RTX
and 1.11–1.12 on Iris. The CPU won all RGBA8 comparisons. At 2048 only
one RTX BC4 RGB8 pair favored the GPU. These measurements support trying
the GPU on large RGB8 inputs on this host. They do not establish an exact
crossover, particularly for native 4096 assets or different CPUs.

## Selecting band counts at 2048

P at `1461b59fa3`, one Windows run per adapter and band count with
`python bench/bc45-benchmark/run.py --bands 2 3 4 5 6 8`. Each pair is
GPU / CPU p50 in µs. Every byte comparison passed.

| Adapter | Format | Source | 2 bands | 3 bands | 4 bands | 5 bands | 6 bands | 8 bands |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| RTX | BC5 | RGBA8 | 1842 / 1023 | 1917 / 1048 | 1725 / 1001 | 1730 / 1189 | 1493 / 1024 | 1597 / 1015 |
| RTX | BC4 | RGBA8 | 940 / 632 | 903 / 633 | 882 / 644 | 1039 / 698 | 927 / 649 | 1010 / 649 |
| RTX | BC5 | RGB8 | 1870 / 1399 | 1850 / 1337 | 1770 / 1377 | 1551 / 1397 | 1525 / 1364 | 1612 / 1389 |
| RTX | BC4 | RGB8 | 967 / 943 | 983 / 963 | 926 / 941 | 1019 / 962 | 1071 / 948 | 1139 / 931 |
| Iris | BC5 | RGBA8 | 2214 / 1053 | 2104 / 1078 | 1931 / 1091 | 2199 / 1062 | 2031 / 1018 | 1979 / 1018 |
| Iris | BC4 | RGBA8 | 1072 / 676 | 975 / 663 | 929 / 670 | 958 / 653 | 1036 / 666 | 1182 / 674 |
| Iris | BC5 | RGB8 | 2522 / 1526 | 2462 / 1433 | 2090 / 1454 | 2500 / 1458 | 1870 / 1409 | 2722 / 1373 |
| Iris | BC4 | RGB8 | 1082 / 989 | 1062 / 952 | 1031 / 1003 | 1081 / 999 | 1093 / 982 | 1364 / 973 |

Four bands gave the lowest BC4 times in all four cases. Six bands gave
the lowest BC5 times for both inputs on RTX and for RGB8 on Iris. Iris
favored four bands for BC5 from RGBA8. Even the fastest GPU runs trailed
their paired CPU times except for a 15 µs lead on RTX BC4 from RGB8.

## Deferring the BC5 staging copy

Q (`956317cfaf`, measured at `24f5a93d0e`) packed BC5 directly into both
initial upload slots. After that, workers prepared each band while the
caller collected the preceding result in its slot. All bytes matched in
two `--large` runs per adapter. Entries are GPU / CPU p50 in µs.

| Adapter | Side | Source | Run 1 | Run 2 |
| --- | ---: | --- | ---: | ---: |
| RTX | 2048 | RGBA8 | 1539 / 990 | 1538 / 942 |
| RTX | 2048 | RGB8 | 1574 / 1349 | 1630 / 1344 |
| RTX | 4096 | RGBA8 | 5435 / 3970 | 5524 / 4047 |
| RTX | 4096 | RGB8 | 5294 / 6441 | 5175 / 6252 |
| Iris | 2048 | RGBA8 | 1984 / 1002 | 1761 / 1006 |
| Iris | 2048 | RGB8 | 2416 / 1414 | 2171 / 1372 |
| Iris | 4096 | RGBA8 | 5834 / 4093 | 5582 / 4019 |
| Iris | 4096 | RGB8 | 5687 / 6312 | 5649 / 6398 |

Compared with P at 2048, the mean of the two RTX GPU medians dropped
from 1737 to 1538.5 µs for RGBA8 and from 1854 to 1602 µs for RGB8.
Iris RGB8 showed no clear improvement at that size.

R (`2f138cc8eb`) tried minimum band counts based on this laptop's 2048
measurements. The minima were removed because this sweep cannot establish
the best queue depth for other machines. S (`b8522c03ef`) keeps P's band
sizing and uses the actual pending readback to trigger BC5 staging. The
first such band determines the allocation size. BC4 packing is unchanged.

## Size sweep with pending-slot staging

S at `3a8a577995`, two runs per adapter with
`python bench/bc45-benchmark/run.py --sweep`. Each cell lists GPU / CPU
p50 in µs. The benchmark visits sizes in ascending order, using aligned
crops of the repeated Avocado maps. All byte checks passed, with zero
device state mismatches.

### RGB8

| Adapter | Side | BC4 run 1 | BC4 run 2 | BC5 run 1 | BC5 run 2 |
| --- | ---: | ---: | ---: | ---: | ---: |
| RTX | 2048 | 1034 / 1040 | 987 / 964 | 1765 / 1436 | 1762 / 1474 |
| RTX | 2304 | 1299 / 1361 | 1283 / 1373 | 2047 / 1962 | 2069 / 1847 |
| RTX | 2560 | 1594 / 1851 | 1617 / 1836 | 2505 / 2460 | 2476 / 2378 |
| RTX | 2816 | 1856 / 2312 | 1605 / 2176 | 2933 / 3143 | 2874 / 2956 |
| RTX | 3072 | 2158 / 2809 | 2101 / 2934 | 3285 / 3757 | 3517 / 4181 |
| RTX | 3328 | 2354 / 3452 | 2194 / 3314 | 3927 / 4735 | 3917 / 4429 |
| RTX | 3584 | 2635 / 3980 | 2679 / 3927 | 4484 / 5282 | 4463 / 5197 |
| RTX | 3840 | 2912 / 4566 | 2934 / 4556 | 4930 / 6015 | 4845 / 5916 |
| RTX | 4096 | 3399 / 5316 | 3295 / 5192 | 5683 / 7357 | 5922 / 6738 |
| Iris | 2048 | 981 / 1000 | 904 / 980 | 1916 / 1506 | 1726 / 1438 |
| Iris | 2304 | 1191 / 1421 | 1145 / 1417 | 2299 / 1937 | 2122 / 1872 |
| Iris | 2560 | 1403 / 1840 | 1294 / 1855 | 2672 / 2463 | 2732 / 2482 |
| Iris | 2816 | 1733 / 2262 | 1756 / 2321 | 3315 / 3078 | 3313 / 3022 |
| Iris | 3072 | 1864 / 2767 | 1833 / 2807 | 3711 / 3739 | 3654 / 3700 |
| Iris | 3328 | 2172 / 3258 | 2196 / 3306 | 4134 / 4413 | 4214 / 4416 |
| Iris | 3584 | 2705 / 3990 | 2577 / 3954 | 4960 / 5270 | 4981 / 5155 |
| Iris | 3840 | 3047 / 4476 | 2957 / 4571 | 6996 / 5997 | 6242 / 6277 |
| Iris | 4096 | 3259 / 5095 | 3520 / 5199 | 8679 / 6790 | 7467 / 6733 |

Both adapters won both BC4 runs from 2304 through 4096. RTX won both BC5
runs from 2816 through 4096. Iris was close to parity at 3072, won at
3328 and 3584, split the two 3840 runs and lost both at 4096.

### RGBA8

The CPU won at all nine sizes on both adapters. The endpoints below use
the same GPU / CPU convention.

| Adapter | Side | BC4 run 1 | BC4 run 2 | BC5 run 1 | BC5 run 2 |
| --- | ---: | ---: | ---: | ---: | ---: |
| RTX | 2048 | 939 / 633 | 930 / 648 | 1680 / 1033 | 1603 / 966 |
| RTX | 4096 | 3541 / 2905 | 3676 / 2844 | 5850 / 4483 | 5658 / 4108 |
| Iris | 2048 | 1010 / 699 | 1036 / 619 | 1918 / 1071 | 1879 / 1037 |
| Iris | 4096 | 3757 / 2794 | 3228 / 2834 | 8203 / 4139 | 6039 / 4333 |

### Measuring 4096 first on Iris

Two additional Iris runs at `2fcd6e032b` used `--large`, which starts with
4096. Both passed the same byte checks.

| Source | BC4 run 1 | BC4 run 2 | BC5 run 1 | BC5 run 2 |
| --- | ---: | ---: | ---: | ---: |
| RGB8 | 2889 / 4933 | 2950 / 5212 | 6367 / 6358 | 5821 / 6473 |
| RGBA8 | 3249 / 2685 | 3204 / 2615 | 5744 / 4045 | 5693 / 3901 |

The first RGB8 BC5 pair was within 9 µs and the second favored the GPU.
The ascending sweep ended with two losses. The runs do not isolate the
cause of this variability. Both adapters share one laptop and the larger
images reuse the same source maps. No device-specific tuning or automatic
CPU/GPU routing follows from these results.

## Exact palettes for narrow channel ranges

T (`851da8bcd9`, measured at `c74df89a51`) replaces sixteen per-texel
score lookups with a packed selector word when the channel range is one
through seven. The palette covers all integer offsets in that range.
The table takes the first matching selector, as the CPU does.

About 89% of roughness blocks and 39% of each normal channel's blocks
in the original Avocado maps have ranges from one through seven. Other
textures can use this path much less often.

Two Windows runs per adapter with `--large`. All bytes matched. Each
cell gives GPU / CPU p50 in µs including transfers.

| Adapter | Side | Format | Source | Run 1 | Run 2 |
| --- | ---: | --- | --- | ---: | ---: |
| RTX | 4096 | BC5 | RGBA8 | 6467 / 4098 | 5241 / 3909 |
| RTX | 4096 | BC4 | RGBA8 | 3759 / 2691 | 3251 / 2675 |
| RTX | 4096 | BC5 | RGB8 | 6213 / 6303 | 5162 / 6291 |
| RTX | 4096 | BC4 | RGB8 | 3422 / 4913 | 3189 / 5021 |
| RTX | 2048 | BC5 | RGBA8 | 1771 / 950 | 1582 / 971 |
| RTX | 2048 | BC4 | RGBA8 | 1054 / 614 | 928 / 626 |
| RTX | 2048 | BC5 | RGB8 | 1896 / 1322 | 1718 / 1466 |
| RTX | 2048 | BC4 | RGB8 | 1103 / 907 | 961 / 968 |
| Iris | 4096 | BC5 | RGBA8 | 5386 / 4013 | 5467 / 3991 |
| Iris | 4096 | BC4 | RGBA8 | 2983 / 2668 | 3000 / 2666 |
| Iris | 4096 | BC5 | RGB8 | 5410 / 6576 | 5032 / 6346 |
| Iris | 4096 | BC4 | RGB8 | 2745 / 5121 | 3042 / 5402 |
| Iris | 2048 | BC5 | RGBA8 | 1848 / 1023 | 1888 / 1209 |
| Iris | 2048 | BC4 | RGBA8 | 1055 / 765 | 771 / 678 |
| Iris | 2048 | BC5 | RGB8 | 1971 / 1629 | 1736 / 1413 |
| Iris | 2048 | BC4 | RGB8 | 896 / 1143 | 805 / 998 |

Both RGB8 cases beat the CPU in both 4096 runs on each adapter. Only
Iris BC4 from RGB8 won both 2048 runs. The CPU was faster from RGBA8.
The RTX runs varied considerably. These measurements precede U's packed
offset arithmetic (`5adba53b52`).

## Packed offsets and sharing upload work

U (`5adba53b52`, measured at `4db2f0506e`) computes four offsets with
one subtraction. Each byte is at least the minimum, so no borrow can
cross a byte boundary. V (`1af77acfc8`, measured at `61bb107aba`) also
packed a share of each band directly on the caller while workers packed
the remaining rows in host storage.

Each cell is GPU / CPU p50 in µs for one Windows `--large` run. Every
output matched. Both adapters share the same Intel Core i7-13700H laptop.

| Adapter | Side | Format | Source | U run 1 | U run 2 | V run 1 | V run 2 |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: |
| Iris | 2048 | BC4 | RGB8 | 865 / 984 | 840 / 1009 | 844 / 1095 | 896 / 1051 |
| Iris | 2048 | BC4 | RGBA8 | 910 / 619 | 737 / 681 | 854 / 734 | 849 / 675 |
| Iris | 2048 | BC5 | RGB8 | 1995 / 1374 | 1751 / 1385 | 2427 / 1432 | 2146 / 1460 |
| Iris | 2048 | BC5 | RGBA8 | 1517 / 981 | 1536 / 994 | 2026 / 1330 | 2100 / 1009 |
| Iris | 4096 | BC4 | RGB8 | 2675 / 4903 | 2792 / 4984 | 2863 / 5262 | 2729 / 4968 |
| Iris | 4096 | BC4 | RGBA8 | 3031 / 2611 | 3167 / 2739 | 3010 / 2727 | 2937 / 2670 |
| Iris | 4096 | BC5 | RGB8 | 4826 / 6303 | 4893 / 6396 | 5280 / 6428 | 5050 / 6380 |
| Iris | 4096 | BC5 | RGBA8 | 5451 / 3922 | 5649 / 3998 | 5506 / 4033 | 5905 / 3952 |
| RTX | 2048 | BC4 | RGB8 | 966 / 978 | 968 / 1021 | 1064 / 961 | 951 / 979 |
| RTX | 2048 | BC4 | RGBA8 | 931 / 626 | 1010 / 675 | 1026 / 656 | 924 / 648 |
| RTX | 2048 | BC5 | RGB8 | 1593 / 1358 | 1691 / 1427 | 1758 / 1383 | 1549 / 1344 |
| RTX | 2048 | BC5 | RGBA8 | 1714 / 1050 | 1714 / 1023 | 1806 / 1063 | 1551 / 1015 |
| RTX | 4096 | BC4 | RGB8 | 3346 / 5294 | 3335 / 5206 | 3695 / 5151 | 3401 / 5014 |
| RTX | 4096 | BC4 | RGBA8 | 3328 / 2617 | 3428 / 2627 | 3818 / 2759 | 3359 / 2649 |
| RTX | 4096 | BC5 | RGB8 | 5426 / 6561 | 5594 / 6772 | 5942 / 6685 | 5192 / 6250 |
| RTX | 4096 | BC5 | RGBA8 | 5544 / 3959 | 5543 / 3986 | 6105 / 4083 | 5371 / 3937 |

U reduced the mean of the two Iris BC5 RGBA8 medians at 2048 from
1868 to 1526.5 µs relative to T. V raised it to 2063 µs. At 4096 the
RTX results varied considerably between V runs. Neither version beat the
CPU from RGBA8. V was discarded.

## Paired BC5 uploads

Z (measured at 0567135635 with --large twice per adapter) combines
batched host packing, vector block stores and paired red and green
words. W, X and Y were not measured separately. Each cell gives GPU /
CPU p50 in µs. Both runs matched the CPU byte for byte. The 4096
case repeats the 2048 image twice along each axis.

| Adapter | Side | Format | Source | Z run 1 | Z run 2 |
| --- | ---: | --- | --- | ---: | ---: |
| RTX | 4096 | BC5 | RGBA8 | 5417 / 3945 | 5405 / 3986 |
| RTX | 4096 | BC4 | RGBA8 | 3214 / 2682 | 3285 / 2725 |
| RTX | 4096 | BC5 | RGB8 | 5336 / 6419 | 5047 / 6297 |
| RTX | 4096 | BC4 | RGB8 | 3125 / 5013 | 2919 / 4924 |
| RTX | 2048 | BC5 | RGBA8 | 1512 / 938 | 1492 / 943 |
| RTX | 2048 | BC4 | RGBA8 | 902 / 609 | 926 / 626 |
| RTX | 2048 | BC5 | RGB8 | 1567 / 1352 | 1577 / 1363 |
| RTX | 2048 | BC4 | RGB8 | 968 / 941 | 963 / 983 |
| Iris | 4096 | BC5 | RGBA8 | 5496 / 4114 | 5326 / 3980 |
| Iris | 4096 | BC4 | RGBA8 | 3144 / 2748 | 3000 / 2698 |
| Iris | 4096 | BC5 | RGB8 | 5000 / 6478 | 4873 / 6407 |
| Iris | 4096 | BC4 | RGB8 | 2695 / 5005 | 2752 / 5097 |
| Iris | 2048 | BC5 | RGBA8 | 1961 / 999 | 1666 / 989 |
| Iris | 2048 | BC4 | RGBA8 | 903 / 676 | 943 / 657 |
| Iris | 2048 | BC5 | RGB8 | 1636 / 1426 | 1636 / 1422 |
| Iris | 2048 | BC4 | RGB8 | 860 / 993 | 839 / 1156 |

Compared with U, the mean of the two RTX BC5 RGBA8 medians at 2048
fell from 1714 to 1502 µs. Iris rose from 1526.5 to 1813.5 µs.
At 4096 both adapters beat the CPU in both RGB8 cases, but neither
won either RGBA8 case. These two sizes do not establish an RGBA8
crossover.

## Parallel readback on RGBA8

The focused --rgba run compares the reference (fd2a46ee4a) with AB
(03b8184130), which copies completed bands on workers while preparing
the next upload. The two versions ran twice each in the same Windows
session. Each cell gives GPU / CPU p50 in µs. Every block matched.

| Adapter | Side | Format | Reference 1 | Reference 2 | AB 1 | AB 2 |
| --- | ---: | --- | ---: | ---: | ---: | ---: |
| RTX | 4096 | BC5 | 5433 / 3980 | 5456 / 3976 | 5415 / 4188 | 5209 / 4109 |
| RTX | 4096 | BC4 | 3336 / 2669 | 3363 / 2628 | 3295 / 2729 | 3372 / 2649 |
| RTX | 2048 | BC5 | 1522 / 968 | 1527 / 939 | 1451 / 941 | 1545 / 951 |
| RTX | 2048 | BC4 | 943 / 655 | 898 / 622 | 859 / 636 | 908 / 645 |
| Iris | 4096 | BC5 | 5604 / 4049 | 5165 / 3948 | 4988 / 4038 | 5206 / 4218 |
| Iris | 4096 | BC4 | 3102 / 2698 | 3002 / 2669 | 3068 / 2777 | 3005 / 2803 |
| Iris | 2048 | BC5 | 1552 / 1018 | 1550 / 1009 | 1514 / 957 | 1436 / 1014 |
| Iris | 2048 | BC4 | 950 / 678 | 786 / 647 | 647 / 635 | 785 / 700 |

At 4096 the BC5 mean of two GPU medians fell by 2.4% on RTX and
5.3% on Iris. The run ranges overlap on Iris. The 4096 BC4 change
was below 1% on both adapters. The CPU won all pairs.

## Fused readback and packing

AD (c6c2e9250f) waited for a slot before distributing both operations
in one parallel loop. Two Windows runs per adapter with --rgba again
matched the CPU exactly. Each cell gives GPU / CPU p50 in µs.

| Adapter | Side | Format | AD 1 | AD 2 |
| --- | ---: | --- | ---: | ---: |
| RTX | 4096 | BC5 | 5552 / 4017 | 5548 / 4016 |
| RTX | 4096 | BC4 | 3135 / 2729 | 3187 / 2668 |
| RTX | 2048 | BC5 | 1588 / 946 | 1533 / 910 |
| RTX | 2048 | BC4 | 854 / 617 | 850 / 613 |
| Iris | 4096 | BC5 | 5727 / 4049 | 5647 / 4125 |
| Iris | 4096 | BC4 | 2936 / 2683 | 3266 / 2880 |
| Iris | 2048 | BC5 | 1839 / 945 | 1768 / 1012 |
| Iris | 2048 | BC4 | 768 / 637 | 753 / 665 |

BC5 slowed down on both adapters relative to AB. On Iris the mean
of the two BC5 medians rose by 11.6% at 4096 and 22.3% at 2048.
The small BC4 improvement on RTX did not carry over to Iris.
Keep AB's overlap between packing and the wait for the previous result.

## Reusing the output for temporary input

AE (5e77fe30a6) restores AB's scheduling and reduces endpoints and
errors per row in the shader. The unfilled suffix of the output holds
packed samples until upload. This removes one 2 MiB temporary allocation
at both tested sizes for BC4 and BC5. A first band too large for the
output goes straight to the upload buffer.

For a padded row of P channel bytes, four input rows occupy 4P bytes
and one row of compressed blocks occupies 2P. When reusing a slot,
the preceding and current bands still have their output space free.
The preceding band is at least as tall as the current one. Together
their output ranges therefore hold the current upload, even for a
short last band. The worker writes only the suffix while the caller
reads back into the disjoint prefix.

Each cell gives GPU / CPU p50 in µs for one Windows --rgba run.

| Adapter | Side | Format | AE 1 | AE 2 |
| --- | ---: | --- | ---: | ---: |
| RTX | 4096 | BC5 | 5247 / 4007 | 5397 / 4167 |
| RTX | 4096 | BC4 | 3187 / 2697 | 3298 / 2683 |
| RTX | 2048 | BC5 | 1449 / 930 | 1465 / 944 |
| RTX | 2048 | BC4 | 840 / 624 | 882 / 662 |
| Iris | 4096 | BC5 | 5026 / 3965 | 5236 / 4006 |
| Iris | 4096 | BC4 | 3124 / 2701 | 3170 / 2860 |
| Iris | 2048 | BC5 | 1688 / 927 | 1632 / 960 |
| Iris | 2048 | BC4 | 742 / 625 | 857 / 647 |

Every output matched the CPU. At 4096 the BC5 mean of two medians
changed by less than 1% on both adapters relative to AB. At 2048,
BC4 and BC5 took 2.5% and 2.7% less time on RTX but 11.7% and 12.5%
more time on Iris. The shader and allocation changes were measured
together in a separate session from AB, so the timings cannot isolate
their effects. AE saves temporary memory but has no demonstrated
speedup across adapters. The CPU won all 16 RGBA8 pairs.
