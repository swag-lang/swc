[prompt 1] bc45 variant L 234ecc331c, --large twice per card, Windows, all exit 0, stable. Parity confirmed: the bench requires CPU and GPU planes and blocks to be equal (bc45.swgs lines 55, 59) and stateMismatches == 0.
XY GPU|CPU p50 us, run1 / run2 (K GPU run1/run2):
RTX: 4096 6697|4121 / 6580|4029 (7170/7066); 2048 1731|1027 / 1773|1012 (1842/1786); 1024 451|278 / 425|269 (446/445).
Iris: 4096 6981|4119 / 6945|4151 (7562/7402); 2048 2147|1023 / 2145|1017 (2142/2061); 1024 562|288 / 788|249 (801/637).
Verdict: keep; about 7% better at 4096 on both cards, neutral at 2048 and 1024.
