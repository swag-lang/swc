[prompt 1] bc45 variant G 6217f192fa (256-bit SIMD + F), head 241e364f83, Windows, exit 0 on both. No regression; small gain on RTX, neutral on Iris.
GPU|CPU p50 us (F GPU p50), GPU p95 at 2048.
RTX 2048: Red 1195|683 (1448) p95 1474; RgbRed 1255|991 (1293) p95 1301; XY 1912|1009 (2032) p95 2265; RgbXY 1825|1398 (1840) p95 2004. RTX 1024: Red 332|156 (365); RgbRed 332|241 (343); XY 486|272 (532); RgbXY 487|347 (504).
Iris 2048: Red 1412|724 (1315) p95 1930; RgbRed 1307|1055 (1283) p95 1625; XY 2050|1060 (2140) p95 2815; RgbXY 2303|1439 (2192) p95 2591. Iris 1024: Red 431|186 (462); RgbRed 551|222 (426); XY 606|310 (603); RgbXY 646|315 (688).
Iris differences are within its dispersion.
