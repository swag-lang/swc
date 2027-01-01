[prompt 1] Prism cooking pilot PASS 1/1 on RTX 4050 (driver 32.0.15.5599), head 2bc9c4b43e (holds e11b0eb065), 17 s. Summary: full chain with mips, warm p50 CPU / GPU ms: image0 2048 17.7/17.1, image1 2048 16.3/13.2, image2 2048 21.7/38.1; 1024: 4.4/8.8, 3.0/5.8, 4.8/12.8; 512: 1.7/5.2, 0.8/3.6, 1.5/6.0. The GPU only ties or wins on two of three 2048 maps; CPU wins below 2048. First cook opens the device: 1.85 s. Full lines:
image=0 width=2048 cpu_first_us=17921 gpu_first_us=1845418 cpu_psnr_db=53.8043104059105 gpu_psnr_db=53.361625139423666 blocks=11408994039948634320
image=0 width=2048 cpu_p50_us=17678 cpu_p95_us=18184 gpu_p50_us=17128 gpu_p95_us=17755
image=0 width=1024 cpu_first_us=5223 gpu_first_us=9198 cpu_psnr_db=53.48875238452849 gpu_psnr_db=53.05308711306687 blocks=2038746644620361826
image=0 width=1024 cpu_p50_us=4427 cpu_p95_us=4618 gpu_p50_us=8816 gpu_p95_us=9340
image=0 width=512 cpu_first_us=1698 gpu_first_us=5469 cpu_psnr_db=52.55309286591118 gpu_psnr_db=52.21885828371886 blocks=7668956696749483255
image=0 width=512 cpu_p50_us=1663 cpu_p95_us=1714 gpu_p50_us=5187 gpu_p95_us=6193
image=1 width=2048 cpu_first_us=17768 gpu_first_us=13096 cpu_psnr_db=50.455478009801126 gpu_psnr_db=50.45397022908814 blocks=13739190457382848066
image=1 width=2048 cpu_p50_us=16286 cpu_p95_us=18272 gpu_p50_us=13175 gpu_p95_us=13423
image=1 width=1024 cpu_first_us=3694 gpu_first_us=8440 cpu_psnr_db=50.369257738538906 gpu_psnr_db=50.36582986570666 blocks=2355802216878179832
image=1 width=1024 cpu_p50_us=2974 cpu_p95_us=3066 gpu_p50_us=5849 gpu_p95_us=11372
image=1 width=512 cpu_first_us=853 gpu_first_us=3830 cpu_psnr_db=50.337114863449415 gpu_psnr_db=50.33091029192232 blocks=9699413055994161953
image=1 width=512 cpu_p50_us=787 cpu_p95_us=851 gpu_p50_us=3557 gpu_p95_us=3634
image=2 width=2048 cpu_first_us=23164 gpu_first_us=35757 cpu_psnr_db=50.17480830889025 gpu_psnr_db=49.90089911136627 blocks=662602242307752713
image=2 width=2048 cpu_p50_us=21714 cpu_p95_us=22868 gpu_p50_us=38086 gpu_p95_us=41547
image=2 width=1024 cpu_first_us=5274 gpu_first_us=13848 cpu_psnr_db=49.84994312888817 gpu_psnr_db=49.58769447463527 blocks=9814346119518456542
image=2 width=1024 cpu_p50_us=4775 cpu_p95_us=4965 gpu_p50_us=12773 gpu_p95_us=13611
image=2 width=512 cpu_first_us=1446 gpu_first_us=6871 cpu_psnr_db=49.66945871473865 gpu_psnr_db=49.409063651057835 blocks=1487274778504866489
image=2 width=512 cpu_p50_us=1481 cpu_p95_us=1578 gpu_p50_us=5951 gpu_p95_us=6699
adapter=Vulkan 4318:10401:2329460736 NVIDIA GeForce RTX 4050 Laptop GPU shader=7441068838481556658
