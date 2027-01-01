[prompt 1] bc45 variant H 007be3e6cf, --bands 4 2 8, Windows, exit 0 on both. One series per card.
GPU|CPU p50 us, order Red, RgbRed, XY, RgbXY.
RTX 2048: b2 1255|643, 1267|1009, 1914|993, 1811|1403. b4 1261|658, 1248|971, 1953|978, 1807|1417. b8 1208|651, 1293|996, 1803|969, 1803|1333.
RTX 1024 GPU: b2 277, 269, 463, 436. b4 349, 336, 499, 479. b8 467, 465, 627, 612.
Iris 2048: b2 1339|691, 1406|1100, 1913|1039, 2378|1483. b4 1344|707, 1202|1101, 2258|1067, 2669|1459. b8 1593|685, 1441|1048, 2184|1022, 2246|1375.
Iris 1024 GPU: b2 359, 367, 679, 630. b4 460, 477, 685, 685. b8 591, 615, 774, 769.
Verdict: choose 2 bands. At 2048 the three counts are equal on RTX and within noise on Iris; at 1024 fewer bands is clearly faster on both (b8 is 35-80% slower on RTX). Worth trying 1 band at 1024.
