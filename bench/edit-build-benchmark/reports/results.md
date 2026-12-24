# Edit-build times of `core`

| Item | Value |
|---|---|
| `swc` | 0.1.1201-dev, built from commit 7c5ddce655 |
| Date | 2026-12-24 |
| Host | Intel Xeon at 2.1 GHz, 4 virtual cores, 15 GB, Linux x86-64, a shared virtual machine |
| Command | `run.py --control --rounds 5 --build-cfg release --num-cores 4` |

```text
compiler         scenario    median s  spread  median MiB   max MiB
swc              clean          0.785  26.6%       127.0     127.4
swc              unchanged      0.763  31.7%       127.0     127.4
swc              edit           0.682  42.4%       126.6     127.0
swc-control      clean          0.801  27.7%       126.8     127.1
swc-control      unchanged      0.848  20.0%       126.8     127.0
swc-control      edit           0.788  22.2%       126.8     127.0
```

`swc-control` is the same compiler, staged twice: the two copies differ by up to 16 percent, which is the
noise of this host. `swc` keeps no compiled code between two builds, so the three scenarios do the same work.
