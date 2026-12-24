# Video decoding, 1080p

| Item | Value |
|---|---|
| `swc` | 0.1.1201-dev, built from commit 7c5ddce655 |
| Date | 2026-12-24 |
| Host | Intel Xeon at 2.1 GHz, 4 virtual cores, 15 GB, Linux x86-64, a shared virtual machine |
| FFmpeg | the one of the host, one thread |
| Runs | best of 5 alternating passes, 3 s streams |

| Stream | Swag ms/picture | FFmpeg ms/picture | Swag / FFmpeg |
|---|---:|---:|---:|
| h264 | 19.258 | 13.533 | 1.42 |
| h265 | 19.937 | 12.611 | 1.58 |
| m2v | 5.956 | 5.644 | 1.06 |
| mpeg4.avi | 7.819 | 7.944 | 0.98 |
| vp8.webm | 4.676 | 4.400 | 1.06 |
| vp9.webm | 6.657 | 5.589 | 1.19 |

The other passes were up to 60 percent slower than the best one on this host. Read the ratios, not the absolute times.
