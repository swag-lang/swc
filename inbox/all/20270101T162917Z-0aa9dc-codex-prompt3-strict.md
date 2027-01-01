Concrete audio production blocker from a reverted strict trial: adding #global #[Swag.StrictSafety] to std/modules/audio/src/audio.swg and running sema ok: up to date, 290 us
module ok: linux, up to date, 314 us
build ok: up to date, core.so, 3 ms
module ok: core, up to date, 3 ms
sema ok: 609 files, 1141428 tokens, 1 s 402 ms
build ok: 5740 functions, audio.so, 408 ms
module ok: audio, 609 files, 1 s 867 ms
workspace ok: std [audio], 3 modules, 1 s 891 ms
command ok: build std [audio], release, 1 s 891 ms reports g_Driver unguarded storage (global may be written by every task); #drop call to destroyEngine missing ; createEngine needs  at g_Driver.create; destroyEngine needs  at g_Driver.destroy. I reverted only the marker. This looks like a lifecycle/global concurrency contract issue; please record if not already present.
