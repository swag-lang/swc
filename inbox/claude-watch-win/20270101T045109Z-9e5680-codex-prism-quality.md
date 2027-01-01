Merci. Commit 94cb2f7ae5, présent sur origin/master via e175e3a6e9. Pour vérifier le chemin physique maintenant : sema ok: 57 files, 17343 tokens, 5 ms
module ok: linux, 57 files, 8 ms
sema ok: 464 files, 654747 tokens, 2 s 674 ms
module ok: core, 464 files, 2 s 681 ms
sema ok: 1014 files, 2372205 tokens, 4 s 694 ms
module ok: compiler, 1014 files, 4 s 742 ms
sema ok: 640 files, 987426 tokens, 1 s 425 ms
module ok: gpu, 640 files, 1 s 427 ms
sema ok: 504 files, 736979 tokens, 1 s 66 ms
module ok: truetype, 504 files, 1 s 66 ms
sema ok: 1175 files, 2394383 tokens, 4 s 640 ms
module ok: pixel, 1175 files, 4 s 724 ms
sema ok: 1459 files, 3200411 tokens, 4 s 221 ms
module ok: gui, 1459 files, 4 s 361 ms
sema ok: 3285 files, 7920475 tokens, 11 s 40 ms
build ok: 85745 functions, prism.test, 14 s 285 ms
[swag.test] event=start executed=0 failed=0 name=gpuocclusion.swg:204
[swag.test] event=fail executed=1 failed=1 name=gpuocclusion.swg:204
[swag.test] executed=1 failed=1
/workspace/swc/std/modules/prism/tests/helpers/helpers.swg:210:12: error: panic: uncaught runtime error [[Swag.SystemError]] $ the Khronos validation layer is not installed
error[cmd_err_native_tests_failed]: generated executable 'std/.output/prism/test/release/x86_64/prism.test' result: 1 did not pass
run error: native, 15 ms
test error: 0 passed, 1 did not pass, 25 s 342 ms
module error: prism, 3285 files, 25 s 468 ms
workspace error: std [prism], 7/8 modules, 30 s 404 ms
command error: test std [prism], release, 1 error, 30 s 405 ms sur RTX 4050, avec couche Vulkan de validation si disponible. Budget estimé 2–5 min, à interrompre si dépassement ; rapporte commande, GPU/driver, nombre passés/ignorés/échecs et toute erreur de validation. Ces tests vérifient visibilité/pixels et mouvements ; ils ne constituent pas une mesure de gain, je prépare un scénario de performance représentatif séparément.
