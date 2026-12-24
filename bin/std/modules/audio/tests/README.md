# Audio test fixtures

Test fixtures live under `fixtures/<extension>/`; file names use lowercase kebab case. Real-world fixtures retain their upstream source and license notes here or in the adjacent `*-license.txt` files.


# Audio fixture sources and licences

The MP3 mono 48 kHz, Opus stereo 48 kHz and Vorbis stereo 44.1 kHz PCM references
are stored with the Audio tests. Video keeps its own copies.

`aac-lc-stereo-44100.aac` is a one-second stereo AAC-LC stream generated for this repository.
Its input is a mathematically generated 440 Hz left-channel sine and 660 Hz right-channel sine,
both with a 512-sample attack, so it contains no third-party recording. It was encoded at
128 kbit/s with glint commit `77738f3ed9b15f627196cc5bbd7f6406814ba2fb`.

- SHA-256: `e002c74b334f68808367d2a0881afa9928efed09f1433a6ead214e452d117b8f`
- License: same as this repository.

`aac-lc-mono-44100-fdk.aac` and `aac-lc-stereo-44100-transients.aac` are ADTS AAC-LC streams
generated from 26,460 synthetic sample frames at 44.1 kHz. No random seed or recording is used.
For mono, with `t = frame / 44100` and `p = 2*pi*(260*t + 150*t*t)`, round
`(0.8 + 0.2*sin(6*pi*t)) * (5700*sin(p) + 800*sin(3*p) + 200*sin(12*p))` to PCM16.
FDK AAC 2.0.3 encodes this signal at 64 kbit/s with afterburner enabled.

For stereo channel `c` (0 left, 1 right), add sine waves at `440 + 220*c` and `2240 + 370*c`
Hz with amplitudes 1,700 and 260. With `d = (frame - 3551 - 793*c) mod 5011`, add
`A * ((96-d)/96)^2` when `d < 96`, where `A` is 10,500 on the left and -8,800 on the right,
then round to PCM16. FFmpeg 9.1 encodes it at 128 kbit/s with `aac_coder=twoloop`,
`aac_pns=0` and `aac_is=0`, exercising all four window sequences.

The matching `.pcm` files are interleaved little-endian PCM16 from FFmpeg 9.1, including
encoder priming and end padding. The encoders are used only to generate test data.

- `aac-lc-mono-44100-fdk.aac` SHA-256: `e9f16073e30bf47c9c59727d5c5a0de23ce38a4811d0615aff39f1937a87110f`
- `aac-lc-mono-44100-fdk.pcm` SHA-256: `f941af40b2c7204eedae6e33c9d3f361613a8b87b243c4b94b502cfa1df96ee8`
- `aac-lc-stereo-44100-transients.aac` SHA-256: `aadaec3d8bb944401ccaa9af305e335da2437a064729cdb9946dd60fea7f14f6`
- `aac-lc-stereo-44100-transients.pcm` SHA-256: `5dce9cc2164bf7be8464f48e6a917030b0f4cb8e66b5c1610dac96c12726f0a5`
- License: same as this repository.

`aac-lc-stereo-44100-intensity.aac` uses the same synthetic stereo input, FFmpeg 9.1 encoder,
and ADTS settings as the transients fixture above, with intensity stereo enabled (`aac_is=1`).
The `.pcm` file is the matching FFmpeg 9.1 decode to interleaved little-endian PCM16.

- `aac-lc-stereo-44100-intensity.aac` SHA-256: `26d0b2f2ad30f31038db6571cb85d8645de05952c086c083a4ce68f12c9760ac`
- `aac-lc-stereo-44100-intensity.pcm` SHA-256: `9b0f40f4edc4db74b2f07fba3fb2ae2ebe6ae621e1170590a9ab9e1c215a9227`
- License: same as this repository.

`aac-lc-stereo-48000-noise.aac` has bands that hold noise in place of coded lines. FFmpeg 6.1.1 encoded it
(`-c:a aac -aac_coder twoloop -b:a 64k -aac_pns 1 -bitexact`) from half a second of seeded white noise with a tone of 400 Hz
on the left and 600 Hz on the right.

- `aac-lc-stereo-48000-noise.aac` (4,224 bytes) SHA-256: `a0eb07e992222040a65a97322a0f9ece078eba158780e84255916f45eee438cb`; same license as this repository.

`aac-program-7.1-48000.aac` and `aac-960-stereo-44100.latm` hold random but valid access units that a script written for
this repository generated, without any recording. The first one has 8 frames of channel configuration 0, whose program names a
center, three pairs and a low-frequency channel. Its elements change their order, and carry pulses, noise shaping, and two
coupling channels: a dependent one and an independent one. FFmpeg 6.1.1 copied it into the `.m4a` and `.mka` files. The
second one has 10 frames of 960 samples with the four window sequences, and the script wrote the same access units into the
`.caf` file. The `.pcm` files are FFmpeg's decode, interleaved: sample frames 1,024 to 3,071 of the first one, and
all of the second one.

- `aac-program-7.1-48000.aac` (9,370 bytes) SHA-256: `07f840bfbd43ec2630d1d70c7b27def7680964b36fa2fdf6731a5f6e532316e0`
- `aac-program-7.1-48000.m4a` (10,125 bytes) SHA-256: `d362e73494528304b36b317831990c8c09397f2b59095dc95d7dbeae06328df6`
- `aac-program-7.1-48000.mka` (10,139 bytes) SHA-256: `c714546a951cd6dd6b23a1759691ba2d9bfa7e61ab8fb23ef9474640457d0e6a`
- `aac-program-7.1-48000.pcm` (32,768 bytes) SHA-256: `91441214eb31c2ae179aed3d4a23f252a0c78c0fc42346ebfd420777f7ab43c0`
- `aac-960-stereo-44100.latm` (2,581 bytes) SHA-256: `80ae65cfa9537d8120ef5616593c86c2fddde37a46101044cb3373b6a98f3b2f`
- `aac-960-stereo-44100.caf` (2,648 bytes) SHA-256: `04fbf2c5c06e8e150e32fa231dae5c9e8b9b7cfef8c500c79d9006e6e66f1fe7`
- `aac-960-stereo-44100.pcm` (38,400 bytes) SHA-256: `40b03e3c1aa659827c7eb5638985f14bd7e96f58ecab8ca429841b67ec1b7192`
- License: same as this repository.

`ffmpeg-latm-stereo-32000.latm` is one second of two synthetic sweeps in LATM elements, whose
configuration comes once every eight. FFmpeg 6.1.1 generated it with
`-f lavfi -i "aevalsrc='0.4*sin(2*PI*(200+4000*t)*t)|0.3*sin(2*PI*(3000-900*t)*t)':s=32000:d=1"
-c:a aac -aac_pns 0 -b:a 48k -flags +bitexact -fflags +bitexact -f latm -smc-interval 8`.
`fate-latm-stereo-48000.latm` holds the first 30 elements of the sound of
`aac/latm_stereo_to_51.ts` in the FFmpeg FATE suite, <https://fate-suite.ffmpeg.org/aac/>, a
broadcast that states its configuration in every element and carries data stream elements. The
`.pcm` files hold sample frames 8,192 to 12,287 of FFmpeg's decode, interleaved.

- `ffmpeg-latm-stereo-32000.latm` (6,761 bytes) SHA-256: `6bc1b8fdcdaf550b4a7da5f5235da0d1c8cf6e6d2701fc42a21c21abcac8c1c6`; same license as this repository.
- `ffmpeg-latm-stereo-32000.pcm` (16,384 bytes) SHA-256: `cccfcd83c096f8a019e34889e483d5fb724faa821c0e5898a75e3d92751f57b1`
- `fate-latm-stereo-48000.latm` (10,405 bytes) SHA-256: `3e8df17fde77ddc20102b3375000c2b10c875efde83ca3c14b82ae3d372ef970`
- `fate-latm-stereo-48000.pcm` (16,384 bytes) SHA-256: `d7fd7234be4e5b3a755eb73b08cd3f2293059a095309eb670622f98eedbfa286`

`he-aac-v1-stereo-44100.aac`, `he-aac-v2-20-32000.aac` and `he-aac-v2-34-48000.aac` hold 24 packets
of HE-AAC each. FFmpeg 6.1.1 encoded their AAC-LC core from synthetic sweeps and noise, and a script
written for this repository added random but valid band replication parameters to every packet, and
parametric stereo ones, in the layouts of 20 and 34 bands, to the last two files. The `.latm` file holds
the packets of the second one, remuxed by FFmpeg. The `.pcm` files hold sample frames 16,384 to
24,575 of FFmpeg's decode, interleaved.

- `he-aac-v1-stereo-44100.aac` (6,939 bytes) SHA-256: `4f2d8e44e6808e7c6e36e698964bfb564859c3a2bcb61ad32e22bb7b3e34cd50`
- `he-aac-v1-stereo-44100.pcm` (32,768 bytes) SHA-256: `59c5177de7fd9aa666020d38c20fef4e0b1bc45e396ae196160bbe661a34c24e`
- `he-aac-v2-20-32000.aac` (6,812 bytes) SHA-256: `330beb7a77db7b680b0bc02823d37592452ffd42100369bcb3beeec2de65a652`
- `he-aac-v2-20-32000.latm` (6,787 bytes) SHA-256: `75e5858e0b9233f9bd7a0a5b72d93e3949fb90973a3f8409e6c8943cdf817c0e`
- `he-aac-v2-20-32000.pcm` (32,768 bytes) SHA-256: `01daac0b87c4a7512b2745acd588995fbba7b7d8d695507c7e56319283228fc3`
- `he-aac-v2-34-48000.aac` (6,233 bytes) SHA-256: `7671ff767250b5dfff32a79ce075cc9c1d7d989ca2d151ea598c71b5d7e0e0c3`
- `he-aac-v2-34-48000.pcm` (32,768 bytes) SHA-256: `8e268ac7d9c6fe88136ffacb436e0aa151ab1e7785a94d49e8261b5c2d290b33`
- License: same as this repository.

`he-aac-960-v1-48000.latm` and `he-aac-960-v2-48000.latm` hold 14 HE-AAC access units of 960 coded samples each, as
DAB+ sends them, the second one with parametric stereo. A script written for this repository made them with random but
valid contents. FFmpeg does not decode this form: the `.pcm` files hold sample frames 9,600 to 17,279 of the decode of
FAAD2 2.11.1, interleaved. The script wrote the `.caf` file from the same units, and FFmpeg 6.1.1 the `.m4a` and
`.mka` files from it.

- `he-aac-960-v1-48000.latm` (3,213 bytes) SHA-256: `df7b805bc50cbbcd856cd5fe0be9730764beda3937db1949a13d5a665f98c226`
- `he-aac-960-v1-48000.pcm` (30,720 bytes) SHA-256: `5d72f2ff0e52052bc78d9356dc1f439916c89510e6eea72f585fda981e1f78c1`
- `he-aac-960-v2-48000.latm` (2,524 bytes) SHA-256: `7ed92350a8970ad0d52ca67b287e6d8e126dc6ff2a7144f019629851dd9ff84c`
- `he-aac-960-v2-48000.caf` (2,547 bytes) SHA-256: `47f29c9538797ceaafa54212e2c245cbca280eaf03116f71a5129707cedcb6a2`
- `he-aac-960-v2-48000.m4a` (3,192 bytes) SHA-256: `db9e840248fa4e5ecdff55f03a02049548e312fe47301d98002e7ff61089fac7`
- `he-aac-960-v2-48000.mka` (2,921 bytes) SHA-256: `3f32403d80a0d84011d4a6a3556b53e8e9824c62e4a4e9a7b587e658234d8762`
- `he-aac-960-v2-48000.pcm` (30,720 bytes) SHA-256: `32df32194356c104b48072e541ea467f4c49948ac2a3a5acbb10e18385f03e2d`
- License: same as this repository.

`aac-main-stereo-48000`, `aac-ltp-stereo-44100`, `aac-lc-stereo-37800` and `aac-lc-stereo-7350` hold 12 access units
each, which the same script made with random but valid contents: the predictions of AAC Main, those of AAC LTP, a sample
rate that is stated in full because no index names it, and the lowest index. FFmpeg 6.1.1 copied the `.m4a` and `.mka`
files, and the script set the last duration in the second `.m4a` one, which FFmpeg left at zero. The `.pcm` files hold sample frames 4,096 to 8,191 of its decode, interleaved. It refuses a rate stated in full,
so it decoded those units under the index whose tables they use.

- `aac-main-stereo-48000.aac` (2,066 bytes) SHA-256: `5959d876f084efa1e59166efcff54d626c14f0aa1a11831f7309d7aa6c2afd30`
- `aac-main-stereo-48000.latm` (2,104 bytes) SHA-256: `3cf4173cecc161f8c0c155a9acab7122817673361eb289aac18f7a337cd8be45`
- `aac-main-stereo-48000.m4a` (2,789 bytes) SHA-256: `39a1ec80ac4852e886dc74d1ba45afc5589b066ef5cbd6a306d559b5ea55ba26`
- `aac-main-stereo-48000.pcm` (16,384 bytes) SHA-256: `4c88ff9788617d9eaa64ccd54a7f47e0c02050440d5780bcf482a9c7b6ad6eb5`
- `aac-ltp-stereo-44100.aac` (4,233 bytes) SHA-256: `191676d3b51a69f2d0381f9b8d11ec1b717308aeef7aa50fa3f64b79edd839f8`
- `aac-ltp-stereo-44100.caf` (4,326 bytes) SHA-256: `821f2df5650b9dfc4f087a13b6da1d8c5607edb7547f68a21a4ee3a4d16d645f`
- `aac-ltp-stereo-44100.mka` (4,679 bytes) SHA-256: `7e77a62aa0defb4e21afffa9cf7a79c5432a2c25cbf625d8237764a7b147385c`
- `aac-ltp-stereo-44100.pcm` (16,384 bytes) SHA-256: `cb81b06fa590508babe2cabf37de26e6f71401804d29ebb6be68c610465c1531`
- `aac-lc-stereo-37800.latm` (3,408 bytes) SHA-256: `3bbad23a40ce7020d7dc22f3f123803053089fd2bf2e23709faae99f95a716ef`
- `aac-lc-stereo-37800.caf` (3,422 bytes) SHA-256: `fac383683d0bb316cf8c3b26677547083f9a8fcdf4961a93c2a399256dffd367`
- `aac-lc-stereo-37800.m4a` (4,063 bytes) SHA-256: `2e9d51b4c30cb2bcb782d53fa5ab61f6abf413526ce46c310c2dabc025cfc080`
- `aac-lc-stereo-37800.mka` (3,775 bytes) SHA-256: `9bf21df263c1c8c367e34d4415c80891814113a0ed39c219bbdb7d0c2ae8036a`
- `aac-lc-stereo-37800.pcm` (16,384 bytes) SHA-256: `6b8668626c5b162026eb2df852cf22b0823e5c28232b000f9b796494c205e8ee`
- `aac-lc-stereo-7350.aac` (2,969 bytes) SHA-256: `7e33882ddd059b44f49dd5d59238453df51f0c97698b0faafa3d6354c28c60b8`
- `aac-lc-stereo-7350.pcm` (16,384 bytes) SHA-256: `83fb91f1185679febdfaa92b0b77569f6ee09eb5f5780299b7b81b3db69c16fe`
- License: same as this repository.

`dts-5.1-48000.dts` is a half-second 1,509 kbit/s DTS Core stream generated for this repository
with dcaenc commit `68ed0d6d370268f04c22cadc9c8fc54a479958ab`. Its six synthetic inputs are
300, 400, 500, 60, 700, and 800 Hz sine waves at amplitude 12,000 in signed 16-bit PCM, assigned
to FL, FR, FC, LFE, BL, and BR. It contains no third-party recording. dcaenc generated only the
fixture and is not a build or runtime dependency.

- SHA-256: `6de5bc7205bd12bb36948215f8bc61cc8230a183670e5389b6b532bb1a04754e`
- License: same as this repository.

`dts-5.1-48000-14be.dts` contains the same coded frames repacked into the format's 14-bit
big-endian transport representation. The repacking changes no coded audio and introduces no
additional source material.

- SHA-256: `8e49755616815440387693f74fbd354fba0561ba97312ee7519426527a4d5757`
- License: same as this repository.

`dts-stereo-44100.dts` is a half-second 44.1 kHz stereo DTS Core stream generated for this
repository with FFmpeg 7.1.5 (`dca` encoder, 768 kbit/s). Its input is synthetic PCM16:
left is a 440 Hz sine at amplitude 12,000 and right is a 660 Hz sine at amplitude 9,000.
The stream contains 44 Core packets (22,528 decoded frames), no third-party recording. Its
`.pcm` reference is the full interleaved PCM16 decode from FFmpeg 9.1; Swag's decode differs
by at most one LSB.

- `dts-stereo-44100.dts` SHA-256: `0ddfb1d6c233eafb0241d00b22bea48376d6d9d2f55ae1466e3f03a7fb651fab`
- `dts-stereo-44100.pcm` SHA-256: `0df83d1cfbce6b38fcd483265a226470cfccf10f846b2adf7ef4726bdd1e8965`
- License: same as this repository.

`dts-6.1-48000.dts` contains eight packets of a synthetic DTS-ES 6.1 sound. FFmpeg's `dca` encoder made the 5.1
core at 768 kbit/s, from sines of amplitude 0.2 at 220, 330, 440, 60, 550 and 660 Hz, and a mono stream at
192 kbit/s, from a sine at 1,100 Hz. A script put the coded bits of the mono frames behind the core ones as
XCh extensions, and set the header fields that announce them. `dts-joint-48000.dts` contains three stereo
frames that a script wrote from a pseudo-random sequence. The right channel codes three subbands and takes
five more from the left one through joint intensity. The `.pcm` files hold the interleaved frames that FFmpeg
decodes from both.

- `dts-6.1-48000.dts` SHA-256: `bbd85b9c5b7b6e4a49588a8688fd985b854848f6d7f676ec0e69d919b7dfd45f`
- `dts-6.1-48000.pcm` SHA-256: `aa482ee951e2b61e14283fb367b43fdb2f344d470d597638c258c46d0a12aa47`
- `dts-joint-48000.dts` SHA-256: `2296a477a87ef412028af016c828de4b47a4494ad2fb79ed1666d8cd1e3708c4`
- `dts-joint-48000.pcm` SHA-256: `69e2ad3ae8c47ba55598936a5cd9cc76a0bc07914d2e1fbb6511f79c2697c4f0`
- License: same as this repository.

The `dts-hd-*.dts` files hold three or four access units of DTS-HD Master Audio each. A script written for this
repository from ETSI TS 102 114 made them from sines and pseudo-random numbers, with the linear, Rice and mixed
sample codes, both predictors, channel pairs, low bits, checksums and downmixes that random choices gave:

- `dts-hd-5.1-48000.dts` has no core. The channels of its second set are mixed into the front pair.
- `dts-hd-7.1-48000.dts` completes a 5.1 core. The low frequency channel is lossless alone, and the side pair is
  mixed into the surround one.
- `dts-hd-stereo-96000.dts` completes a 48 kHz core with samples of 16 bits.
- `dts-hd-stereo-192000.dts` has no core and two frequency bands.
- `dts-hd-smooth-48000.dts` spreads each lossless frame over two access units, which start one unit early.

The `.pcm` files hold the upper 16 bits of the samples that FFmpeg 6.1.1 decodes. For the file at 192 kHz, they come
from the same script without the upper band. FFmpeg plays the core alone where its decoding starts: the tests skip the
first access unit of the 7.1 file, and the second one of `dts-hd-smooth-48000.pcm` is the sum of the core and of the numbers that
the script coded.

The `.mka` and `.m4a` files of the same names were written with `ffmpeg -f dts -i NAME.dts -c copy -bitexact`.

- `dts-hd-5.1-48000.dts` SHA-256: `e1bfc2a6c36f6c3ab85a1de08d3778a26e2d1a20cac70ffa76c9bdb84532e8a5`
- `dts-hd-5.1-48000.pcm` SHA-256: `550476bed59452eb370db444aa60000d5114354ac49489befda55aeacf7f69f3`
- `dts-hd-7.1-48000.dts` SHA-256: `0495cd1be8795d372e05f3a1b057a7bc0535d12aa70edaaa30124ed1e187ff93`
- `dts-hd-7.1-48000.pcm` SHA-256: `76d3683e125d46e72b56867281dc95b345862848d86cec60cd4559d0517704a0`
- `dts-hd-stereo-96000.dts` SHA-256: `7b5c5670ffc163ea22cd38424a8d838abf080b3123de904486a5eb55365bc722`
- `dts-hd-stereo-96000.pcm` SHA-256: `c40e9dab8cee82df3e4f55fcba6d0c0655d3cc3504015ef980f5393279eba108`
- `dts-hd-stereo-192000.dts` SHA-256: `acbfba905639d611929889a2632d9be16f607d9c506c13d3f3aa7a260468278b`
- `dts-hd-stereo-192000.pcm` SHA-256: `7882cdf9ef7301457a5bcd797d02b4d1fe99ee78f4ce3b42add1e2bc3e62b4bc`
- `dts-hd-smooth-48000.dts` SHA-256: `9f0b3849b55042f1d7627132bf4a12698e20dae611ab9526f3d01617986d731f`
- `dts-hd-smooth-48000.pcm` SHA-256: `07b84c31dcc7450bcd8b732f9c9be43a34d20ce3f9fb1890395ced156177ba47`
- `dts-hd-7.1-48000.mka` SHA-256: `49c6c00ffb2ba468ffbbab309bb164c76dbe1b85c0e5c628ff32b74ba2ca3cc2`
- `dts-hd-7.1-48000.m4a` SHA-256: `0c387d4a733e236e06775367804ac9e26fabed36c0bd9ce9e9f723bc48b4f2bf`
- `dts-hd-stereo-96000.mka` SHA-256: `b064161a3e701661fc825f125337dca1681f53604644a89f16cb083fc89c8c7b`
- `dts-hd-stereo-96000.m4a` SHA-256: `5e61c68b5b1d06b86077cd76ec5bc70a3f5c990b92e0f4faca0ab0a20a79cb94`
- `dts-hd-stereo-192000.mka` SHA-256: `d91be612001e0eb60ca70ac2164a36bb54121f26011fbcac92652a5d7a505b0f`
- License: same as this repository.

The lossy extensions of DTS-HD have three files of the same kind, of three access units each:

- `dts-hd-hra-7.1-48000.dts` has finer samples for a 5.1 core (XBR), and the back pair (XXCh), which is mixed into
  the core and has joint bands.
- `dts-hd-hra-stereo-96000.dts` has the bands above 24 kHz (X96) in the extension substream, with prediction and joint
  bands.
- `dts-96-24-stereo-96000.dts` has them in the core frame.

Their `.pcm` files hold what FFmpeg 6.1.1 decodes, in 16 bits. The tests permit two steps of difference, because
the format does not define the last bits.

- `dts-hd-hra-7.1-48000.dts` SHA-256: `11877c7b1d0a02743de98c8af693de586da6b8f73ca9f220839286e0bce9f91f`
- `dts-hd-hra-7.1-48000.pcm` SHA-256: `7f67d9e15b009ba8b6acb2050324b960ad7c61f4a04838d9c7b40e344364f0c9`
- `dts-hd-hra-stereo-96000.dts` SHA-256: `4e0cd118ab2d8a022293b338392a5ada6ccc07528aee21b9f18c677fa08d5e24`
- `dts-hd-hra-stereo-96000.pcm` SHA-256: `75c8c7eef2a7a9333bd169e7b6bc4304c2113810bc1069eb5f75e17e8f62037e`
- `dts-96-24-stereo-96000.dts` SHA-256: `4ddbc93661833e76779699290b205593e25ec58b68f11369a21aaf864e06e3f0`
- `dts-96-24-stereo-96000.pcm` SHA-256: `4bc14029b87473f89046e73f114c7067ef97fdc96fb93cced6f128c7e3946dae`
- License: same as this repository.

`dts-5.0-24000.dts` is a half-second 24 kHz five-channel DTS Core stream generated for this
repository with FFmpeg 7.1.5 (`dca` encoder, 768 kbit/s). Its synthetic PCM16 inputs use 311,
421, 523, 647, and 809 Hz sine waves at amplitudes 9,000, 9,000, 8,500, 8,000, and 7,500, in
FFmpeg's `5.0(side)` input order. The DTS Core header maps the decoded WAVE channels to FL, FR,
FC, BL, and BR. The stream contains 24 Core packets (12,288 decoded frames), no third-party
recording. Its `.pcm` reference is the full interleaved PCM16 decode from FFmpeg 9.1; Swag's
decode differs by at most one LSB.

- `dts-5.0-24000.dts` SHA-256: `6d77f45cc52d8224de2d179e9ec69c4185ee4e665d43cb7bbe90c78d09ee204d`
- `dts-5.0-24000.pcm` SHA-256: `c8871b628592f2786ad4ee42d521b8daae801b903306c95d99796b7c87197911`
- License: same as this repository.

`aac-lc-5.1-48000.aac`, `ac3-5.1-48000.ac3`, and `eac3-5.1-48000.eac3` are half-second 48 kHz
5.1 streams generated for this repository with FFmpeg
`N-126262-g1019f8f036-20260824`. Their six synthetic inputs are 300, 400, 500, 600, 700, and
800 Hz sine waves at amplitude 0.18, assigned to FL, FR, FC, LFE, BL, and BR. They contain no
third-party recording. AAC uses 192 kbit/s; AC-3 and E-AC-3 use 384 kbit/s. FFmpeg generated only
the fixtures and is not a build or runtime dependency.

- `aac-lc-5.1-48000.aac` SHA-256: `3bc938af79954ea01409ea092325bdb48abdf945fb8e987818dc03f1360d7b16`
- `aac-lc-5.1-48000.pcm` is the 25,600-frame interleaved PCM16 reference decoded from this AAC stream with FFmpeg 9.1. Swag's decoded output measures 1.02 LSB RMS error and 37 LSB peak error.
- `aac-lc-5.1-48000.pcm` SHA-256: `d8419351632e51092d2c9045ac189375c44e94a14be6ac699800811bc0300190`
- `ac3-5.1-48000.ac3` SHA-256: `62398152fe980bbcb9dc149e4ad31aaceb13dd7bc0462c1ce3eeb48a8d54b685`
- `eac3-5.1-48000.eac3` SHA-256: `828691e88bdacef3ce7ea18147463a7dfb4b5b6f52b6a7234d4ca5aa6e7fe21d`
- License: same as this repository.

`ac3-5.0-48000.ac3` and `eac3-5.0-48000.eac3` contain the first three frames of
synthetic 48 kHz 5.0 tracks. For source frame `n` and WAVE-order channel `c`, the PCM16 input is
`round(12,000 * sin(2*pi*frequency[c]*n/48,000 + 0.37*c))`, with frequencies
`[167, 199, 241, 313, 337]` Hz. FFmpeg 7.1.5 encodes each two-second track at 384 kbit/s.
The accompanying `.pcm` references are the corresponding 4,608 interleaved frames decoded from
the complete streams by FFmpeg 9.1. They contain no third-party recording.

- `ac3-5.0-48000.ac3` SHA-256: `dec6c0aaaaea20a93c368c089fab4a6bb0dacd0db8da6c839db5e301da79a267`
- `ac3-5.0-48000.pcm` SHA-256: `42319d5ca4b7a148fa61f39971c0249613661320b177a5a7b1ed26cfd6aaa3d7`
- `eac3-5.0-48000.eac3` SHA-256: `c866e875206a3e9e925c1d345cc31dd86c95ca34fdd1cf5b96596aa3bebd92e0`
- `eac3-5.0-48000.pcm` SHA-256: `d5a3c5afdc00f115eb1ad01d1dd22f3bb634ddc60012e32ddd7ec2716046a6b6`
- License: same as this repository.

`eac3-7.1-48000.eac3` contains three packets of a synthetic Dolby Digital Plus 7.1 sound. Each is an
AC-3 5.1 frame at 384 kbit/s followed by a dependent E-AC-3 frame at 192 kbit/s, whose channel map 0x1A00
names the side and back pairs. FFmpeg encoded both parts from sines of amplitude 0.2: 220, 330, 440, 60, 550 and
660 Hz for the core in WAVE order, and 1,100, 1,320, 1,540 and 1,760 Hz for the four others. FFmpeg writes only
independent substreams, so a script rewrote the headers of the second part: the substream type, the
channel map, and the removal of the converter fields. The `.pcm` file holds the 4,608 interleaved frames that
FFmpeg decodes from the result.

- `eac3-7.1-48000.eac3` SHA-256: `a5f256a057db6b5c5379fded89e4e358eee2ab320fbe29ae02cca80513229f1c`
- `eac3-7.1-48000.pcm` SHA-256: `32589fb0a33e0019f546b55e7285178b5c5fbbaa6dcdbd906cb65f5a7e59acc1`
- License: same as this repository.

`ac3-3.0-48000.ac3` and `ac3-quad-48000.ac3` are the first three frames from synthetic 48 kHz
multichannel benchmark streams generated with FFmpeg 7.1.5. The 3.0 source channels are
FL/FR/FC; quad channels are FL/FR/SL/SR. Their distinct fundamentals are 167, 199, 241, and
51 Hz respectively, with a harmonic and deterministic transient/noise envelope. FFmpeg's AC-3
encoder used 256 kbit/s for 3.0 and 320 kbit/s for quad. The corresponding 4,608-frame PCM16
references are the first frames of continuous FFmpeg 9.1 decodes. They contain no third-party
recording.

- `ac3-3.0-48000.ac3` SHA-256: `c102c9154276f737980977365757f5b5869de5a6ca2e97c6a7ea94b030789ad7`
- `ac3-3.0-48000.pcm` SHA-256: `ae38dd12dedf9206409377c7018c4fac5b4c4b267fb746b28f95eeabfdcbb207`
- `ac3-quad-48000.ac3` SHA-256: `3533321ed5ae684b434837be13be2cafadb9f06b35cd2f78cf0259e82e225434`
- `ac3-quad-48000.pcm` SHA-256: `546eabf311387e1d9696b10825156362df505fd2cb13e9f8b0e6860889f00779`
- License: same as this repository.

`ac3-3.1-48000.ac3` contains the first three frames of a synthetic 48 kHz 3/1 source with
WAVE order FL, FR, FC, BC (speaker mask `0x0107`). Its four PCM channels are 167, 199, 241, and
337 Hz sine waves at amplitudes 11,000, 9,500, 9,000, and 8,000, with phase offset `0.23*c`
for channel `c`. FFmpeg 7.1.5 encoded the source as AC-3 at 448 kbit/s. The accompanying 4,608
frame PCM16 reference is the corresponding prefix of the full stream decoded by FFmpeg 9.1.
It contains no third-party recording.

- `ac3-3.1-48000.ac3` SHA-256: `d458e5cfe0b7843806a34c308b5150125ec3edec234e02b449835abb76c620c3`
- `ac3-3.1-48000.pcm` SHA-256: `f4a6b3c34097fe1607767e7426cfb6bd3382ad4f9b675a6aad2f2e0330fc7a62`
- License: same as this repository.

The reduced-rate `ac3-mono-12000`, `ac3-mono-24000`, and `ac3-stereo-22050` fixtures
hold four synthetic sinusoidal frames each. FFmpeg 9.1's AC-3 encoder was adapted
for fixture generation to write legacy bitstream IDs 9 and 10 and use their
corresponding bit allocation at half or quarter rate. The unmodified FFmpeg 9.1
decoder generated the interleaved PCM16 references and verified the frame CRCs.

- `ac3-mono-12000.ac3` SHA-256: `77f3aa7caf3c0aca8c2b6dca7f42bff0194f9f970ca257a1225f3f4ae742920d`
- `ac3-mono-12000.pcm` SHA-256: `46a783e73783466df5ab082b18ad462558ad7f9463a51c3ba22dc3e6593031bb`
- `ac3-mono-24000.ac3` SHA-256: `5d38ff0a5bde4517e83735fa92fc3e859f27598546b2b70adda842cac5a97136`
- `ac3-mono-24000.pcm` SHA-256: `90ceee21a6d6dda8e07e407b011434a2f37617e5bfd8991f566be5d30c3644eb`
- `ac3-stereo-22050.ac3` SHA-256: `8b01ceb286166510420acda07e20dfc0741a7740927ff2564af78738ffeae7c9`
- `ac3-stereo-22050.pcm` SHA-256: `caa63a6ca91c8e8c1410302adf51a84d52c049e0cfedd7d9ea678b53e0d2c5a9`
- License: same as this repository.

Swag's decode of AC-3 and E-AC-3 differs from FFmpeg 6.1.1 in these ways, and in no other when the levels are
compared band by band:

- FFmpeg applies the dynamic range control words of the stream. Compare with `-drc_scale 0`.
- The noise in place of coefficients that have no bits comes from another generator. It has the same level, except
  under the hybrid transform of E-AC-3, where FFmpeg's is 3 dB louder than the scale of 0.707 that the standard
  gives, and it changes the coefficients that spectral extension copies.
- FFmpeg does not have the first vector of quantizer 4 of the hybrid transform (ETSI TS 102 366 V1.4.1, table E.3.4)
  and shifts the others by one. The values here match the standard.
- FFmpeg conceals a last frame that the file cuts short. Swag leaves it out.

`eac3-stereo-48000.eac3` is a half-second 128 kbit/s E-AC-3 stream made by the same FFmpeg
build from synthetic 440 Hz left and 660 Hz right sine waves. Its encoder output uses standard
coupling and rematrixing, complementing the multichannel fixture.

- SHA-256: `4b5cfef8680e681e82745a30abe5166fbfc316908b504f13b8e487da8e78ef4c`
- License: same as this repository.

`eac3-mixed-blocks-48000.eac3` contains five contiguous mono frames at 48 kHz with 6, 1, 2, 3,
and 6 audio blocks (1,536, 256, 512, 768, and 1,536 samples). The 4,608-frame source is
synthetic: sample `n` is `round(9,000*sin(2*pi*523.25*n/48,000))`. FFmpeg 7.1.5 encoded each
contiguous slice as one E-AC-3 frame, using 192 kbit/s for six blocks, 4 Mbit/s for one block,
2.5 Mbit/s for two blocks, and 1.5 Mbit/s for three blocks; the five encoded frames were
concatenated. On the 1-, 2-, and 3-block frames, the informational-metadata flag is set and its
optional metadata fields, including the source-rate flag, are zero-filled. The original
converter-sync bit is retained, and two bytes of frame padding make room without changing the
coded audio. This makes the short frames independently parseable while the test follows one
decoder through all packet boundaries. The PCM16 reference is the continuous decode from FFmpeg
9.1. It contains no third-party recording.

- `eac3-mixed-blocks-48000.eac3` SHA-256: `99b7be7ae0d822afb3531f38e9d2091335c11cbc01a3256d80266003408fea4d`
- `eac3-mixed-blocks-48000.pcm` SHA-256: `f77f7a96fa9d4de6c05f1a74c9680f3ac6f7630f0ae241be25af8c7511eec835`
- License: same as this repository.

`eac3-mono-32000.eac3` contains three independent mono frames encoded by FFmpeg 7.1.5
at 96 kbit/s, with a synthetic mix of 337 Hz and 1,219 Hz sine waves at amplitudes
0.16 and 0.05, plus a 2,993 Hz cosine at amplitude 0.03. The `.pcm` reference is
interleaved PCM16 from FFmpeg 9.1.

`eac3-mono-24000.eac3` uses the first three frames of a mono FFmpeg 7.1.5 stream
encoded at 48 kHz and 128 kbit/s, with amplitudes 0.18, 0.07, and 0.03 for the same
tones. Set `fscod=3` and `fscod2=0` to signal 24 kHz with six blocks per frame and
recompute the trailing CRC-16 (polynomial 0x8005). The resulting first tone is
168.5 Hz. Swag checks the reduced-rate geometry and tone. FFmpeg 9.1 does not
decode this sample-rate mode.

- `eac3-mono-32000.eac3` SHA-256: `54a220d56152b3e1ac5b55e7bd13941853a5b2d04a61092c29424261fb1ebbf1`
- `eac3-mono-32000.pcm` SHA-256: `29afb98d5bc0b3a18861c8e7f23f027a00a3805786e96a01f0a56a4d46f4089e`
- `eac3-mono-24000.eac3` SHA-256: `7e3b73b727097dfc5d8a2c59c03e4b1f0960a6d16137a909b62a6b28352386eb`
- License: same as this repository.

`flac-stereo-44100.flac` and `flac-5.1-48000.flac` are FLAC streams generated for this repository
with PyAV 17.1 from mathematically generated sine waves, so they contain no third-party recording.
The stereo file is one second of a 440 Hz left and 660 Hz right sine at 44.1 kHz; the multichannel
one is the same half-second six-tone 5.1 input as the fixtures above. The encoder chose 4,608
sample frames per FLAC frame.

`flac-stereo-44100.pcm` and `flac-5.1-48000.pcm` are the interleaved 16-bit inputs those two files
were encoded from. FLAC is lossless, so they are what a correct decode must produce, byte for byte,
and they were not produced by this module.

- `flac-stereo-44100.flac` SHA-256: `079c942489f90df0093df3f80eae4dafdd796a536a21b1d50169d615c1c49f53`
- `flac-stereo-44100.pcm` SHA-256: `39c52cb32e0e8ca25d7f4af7565e37f7794bdd8dba7adc16890645a0a5c3073c`
- `flac-5.1-48000.flac` SHA-256: `c6bf538b517d18795cccd5317f44f1c0b996da783ce12f9ee93cde122a98d3a2`
- `flac-5.1-48000.pcm` SHA-256: `e2038b86051b34518ae4b5ce35db8d7d23cdcade1c846e066a0c19fe499e63e6`
- License: same as this repository.

The FLAC sample-width fixtures contain deterministic integer ramps generated for this repository.
libFLAC 1.5.0 encodes 69 frames at compression level 8 with 32-frame blocks and streamable subset
disabled. The expected little-endian PCM16 is calculated from the source ramps by shifting each
sample to 16 bits. FFmpeg 9.1 produces the same interleaved samples.

For each zero-based frame and channel, the ramp combines `(channel + 3) * 1447 * frame` with
`(frame + phase) >> 2` using XOR, shifts the result left by `max(0, bits - 13)`, and wraps it to
the signed source width. Phases for the 4-, 8-, 12-, 20-, 31-, and 32-bit multichannel files are
0, 1, 2, 3, 3, and 2. If `(frame + channel) % 37 == 0`, the sample is the signed minimum.
Otherwise, if `(frame + 2 * channel) % 107 == 0`, it is the signed maximum. At other positions
where `(phase + channel) % 2 == 1`, the ramp clears up to four low bits, leaving the sign bit.
For the 32-bit mid/side file, the left channel starts at signed maximum and follows
`INT32_MAX - frame * (140801 << 7) + 43 * frame * frame`. The right channel is its negation
plus `frame % 11 - 5`, with signed wrapping. Frame zero uses the signed maximum and minimum.
libFLAC uses mid/side on its first frame and the side needs all 33 bits.

| Fixture | FLAC SHA-256 | PCM16 SHA-256 |
| --- | --- | --- |
| `flac-mono-4bit-11025` | `2ae70d410e1e0a85bd66f37f809c827cade79b1f665959aa96fb19e989789d15` | `a2f14e7b71a998d43da4151eded5209ff0cecf7f6c26d344f35db75c26ceff98` |
| `flac-stereo-8bit-12345` | `e5c06ed6e6db4649296e14b67d478d7f296e5da531ce22cea727e6b420c2f49e` | `d0f4bc00fe347a2f6ed87b8277d360f9ecbc2daf8a1d34d802532e2ed12b0cf1` |
| `flac-3ch-12bit-192000` | `1b705c13766ec5791028483e7a96110e69534961ef5d00ddde073bd8d7915e8c` | `0b59ead089673fe0a8167f608857e5525de9af6d27eab50db6670dd5d4b44e7c` |
| `flac-quad-20bit-250000` | `fb19e607831a2825611182fc56779798c7dba28a78ac7176f961596086b9db43` | `e00da588df1335a1d14e347cd43eabbd029149784c4e3084d0ff78c7707b45e3` |
| `flac-6.1-31bit-44100` | `ed7bd4df6a3c9c3aa74ae3a489d6703005297c0590cd34752fefc71b97d7faca` | `11e8a333dcdb8b74e9057a0203dc1c066f4a4d5678e41999908603f3ad9b8f30` |
| `flac-7.1-32bit-48000` | `d22bcca9cc61edbf96dec76c90d26a47a79373b864771707735c560258fcc4fe` | `2f88c61ee0ffe5af3e3e1a57ec7c085986466742b0087eac2d95dc482ae58094` |
| `flac-mid-side-32bit-48000` | `d749398195aceec184e6f95253949a88df4ed12df9c139c7c2611fac91a9a235` | `7f69cec8d1fd516ca12083bb04285cd39fabe9fe2853e2c80e875f013c6042f0` |

The fixtures share the repository license.

`flac-4.0-20bit-250000.flac` has the same coded frames as `flac-quad-20bit-250000.flac`. Its
Vorbis comment replaces the empty comment list with `TITLE=Deterministic four-channel ramp`
and `waveformatextensible_channel_mask=0x0107`, keeping the original vendor string. The
explicit layout uses front left, front right, front center, and back center. Its PCM16 bytes
match the untagged quad fixture. FFmpeg 9.1 reports masks `0x0107` and `0x0033`, respectively.

- SHA-256 `ad5dcba225ce70e8ecd967caf98dc7eaaab19e2af9fc5438ceea15e7a8258397`
- License is the same as this repository.

`flac-quad-20bit-250000.oga` and `flac-4.0-20bit-250000.oga` wrap the respective native
FLAC fixture’s STREAMINFO, Vorbis comment, and three coded frames in an Ogg FLAC 1.0 stream.
The Ogg serial number is `0x464C4143`. Both use a dedicated identification page and a final audio
page whose granule position is 69. The tagged fixture adds a description field with 270 `x`
characters before its other Vorbis comment fields, so its speaker mask is on the continuation
page. Both files decode to the same PCM16 as the native fixtures in FFmpeg 9.1.

- `flac-4.0-20bit-250000.oga` SHA-256 `eefbaf212e34f9429ce6cdd66f9d566861d2b3fe082adfd1dbeb9bcfac5576d3`
- `flac-quad-20bit-250000.oga` SHA-256 `21937830c7845730fbbb262051666c0eb681d1ca50ee03478e42e70639ad4335`
- License is the same as this repository.

The original MPEG Layer III fixture matrix was generated for this repository with libmp3lame
through PyAV 17.1 from mathematical inputs, so it contains no third-party recording. It covers each
sampling frequency of the three MPEG versions, because each frequency
selects a different scalefactor band table and a wrong one is silent about itself:
`mp3-stereo-44100` (joint stereo, 128 kbit/s, with an ID3v2 prologue, an encoder information
frame, and a stated encoder delay) and `mp3-mono-48000`, `mp3-mono-32000` for MPEG-1;
`mp3-mono-22050`, `mp3-mono-24000`, `mp3-mono-16000` for MPEG-2; and `mp3-mono-12000`,
`mp3-mono-11025`, `mp3-mono-8000` for MPEG-2.5. All but the first carry no tag of any kind.

`mp3-transient-44100.mp3` is half a second of clicks over a noise floor with two sweeping tones,
encoded at 320 kbit/s. Its content is what makes an encoder switch to short and mixed blocks and
fill the escape-coded Huffman tables with values above fifteen; a steady tone reaches neither.
`mp3-transient-22050.mp3` uses synthetic attacks at MPEG-2's 22.05 kHz mono rate, encoded at
160 kbit/s, to exercise short blocks with the lower-rate granule and scalefactor layout. It was
generated with FFmpeg's libmp3lame encoder; its PCM16 reference is an FFmpeg decode.

`mp3-mpeg2-stereo-22050.mp3` is a one-second synthetic stereo source at 22.05 kHz, encoded
with FFmpeg 7.1.5's libmp3lame encoder at 64 kbit/s and joint stereo. Left and right use separate
frequency sweeps and high-frequency tones, with four channel-specific decaying transients. The
Xing header is omitted so its reference includes the complete decoded frame stream.

- `mp3-mpeg2-stereo-22050.mp3` SHA-256: `862c4800531bb07f216d7142e95b14018c8a891909d2fd6545f6de173e1a84ed`
- `mp3-mpeg2-stereo-22050.pcm` SHA-256: `01190ad54156b791e1a9dab42183ebee2101e9d86076d815c7d75cfa43f8d460`
- License: same as this repository.

`mp3-mpeg25-gapless-11025.mp3` is a 3,307-frame mono source at 11.025 kHz encoded at 64 kbit/s
with FFmpeg 7.1.5's libmp3lame encoder. Its Info/LAME metadata records 576 priming frames and
725 padding frames; after the decoder's 529-frame synthesis delay is accounted for, Swag trims
1,105 frames at the start and 196 at the end. The matching PCM16 file is FFmpeg's gapless decode.

The matching `.pcm` files are those streams decoded by FFmpeg to interleaved 16-bit samples, which
is what the tests compare against. Layer III is lossy, so the comparison is a bounded root mean
square difference rather than an equality.

- `mp3-stereo-44100.mp3` SHA-256: `c09ea20f1d875695c574a01de984b1c727798099280e6d4130add367cf3d9f45`
- `mp3-mono-48000.mp3` SHA-256: `08359a63d96e8e941ad3bda36b4fa2f66dfa8cf8916a339c1f8d16592a239749`
- `mp3-mono-32000.mp3` SHA-256: `7252de654fc40982e3fccbcdceefc49546f9e8516453f114ebaf8abc3f691805`
- `mp3-mono-24000.mp3` SHA-256: `94c606972a80b3153b8e20aa71007e8dec12dd8c77b10d196b5ee18a0316043b`
- `mp3-mono-22050.mp3` SHA-256: `4bee25151393130c8eace7060123be26c6768f7ab758b924ba14fdf38755ac99`
- `mp3-mono-16000.mp3` SHA-256: `a834631631d8e8cbeb9a548fe33651ac52f0f5b0febb96c3463fecf13a6510bf`
- `mp3-mono-12000.mp3` SHA-256: `8ee0fcbf9b51406c0c0a94772735f6c4c4999cdba66a798fb2b9406340ef4ffe`
- `mp3-mono-11025.mp3` SHA-256: `ba3e6ba30c1315fe022108a74902e409d2da9a285a85912328a13bd538c2999a`
- `mp3-mono-8000.mp3` SHA-256: `54793986597864888120dfa127f9c7251052a754b75fae7d0405a8e8b076c145`
- `mp3-transient-44100.mp3` SHA-256: `3346c3b37db162740577ecec40b350e4df34c351789e79fb407b7cd3d8571e12`
- `mp3-transient-22050.mp3` SHA-256: `ee760b1026dfc2763589fb062b6bf5d38ed2d7bb99b49f9c1553143595ad79ec`
- `mp3-transient-22050.pcm` SHA-256: `837e4a6d968103474f494486162d9a2916ea9dfd4eb4f49feb4620b5f58f9db8`
- `mp3-mpeg25-gapless-11025.mp3` SHA-256: `cd37b478074361b084f9501d88472a4bc723240b35e5e552b9e48fc2eeb37909`
- `mp3-mpeg25-gapless-11025.pcm` SHA-256: `0d580d562640cc9771432c2d375a003b8df6c74d0d715657cfb984ed6efff247`
- License: same as this repository.

`adpcm-ms-stereo-22050.wav`, `adpcm-ms-mono-8000.wav`, `adpcm-ima-stereo-44100.wav`, and
`adpcm-ima-mono-11025.wav` are one-second ADPCM WAVE files generated for this repository with the
FFmpeg libraries bundled by PyAV 17.1.0 (libavformat 62.12). The stereo inputs are synthetic 440 Hz
left and 660 Hz right sine waves, the mono inputs a 300 Hz sine wave, all at amplitude 0.18 with a
512-sample attack, so they contain no third-party recording. The `.pcm` file beside each one is the
interleaved 16-bit PCM FFmpeg decodes from it, block padding included. FFmpeg generated only the
fixtures and is not a build or runtime dependency.
- `adpcm-ms-stereo-22050.wav` SHA-256: `73a0ff666e44bcb5f219e951ed2fec59c5e2ceb612e96415131456dfedf5625a`
- `adpcm-ms-mono-8000.wav` SHA-256: `841dad9e3f14bd578e4107bbcf4136bbc366dde53c1e2c567402879ae3fe4bcb`
- `adpcm-ima-stereo-44100.wav` SHA-256: `00d370166e7d30bab7e405335724348eee24f2c36a2c6dd5d7f4e7f9d119ceb8`
- `adpcm-ima-mono-11025.wav` SHA-256: `b1d255f10ec34b383493891d6843c6e9bf3d5eacbc38f206574914363deb2bbe`
- License: same as this repository.

The `wav-g711-*` files are synthetic stereo 8 kHz WAVE files with 256 frames. At frame
`i` the channels carry the G.711 code bytes `i` and `255 - i`. The classic headers use
tags `0x0006` (A-law) and `0x0007` (mu-law). The extensible headers use the corresponding
subtype UUID and stereo mask `0x3`. Each `fact` chunk declares 256 frames. FFmpeg 9.1
and 7.1.5 decode both headers to the same 1,024-byte interleaved PCM16 reference.

- `wav-g711-alaw-extensible.wav` SHA-256: `4dc28fe778b1b51c73da84c2ce7ff51f0108dc1f2766e33eb900b1a8d37fe2c1`
- `wav-g711-alaw.pcm` SHA-256: `7967cc01ed1d28560003f4b91de960ce72c2d960c863233d1d20d55d83fbacc7`
- `wav-g711-alaw.wav` SHA-256: `34477e0e7f8993481f62c2099e5d2de6ec05eb3dd715777826bbc0a26860e3e5`
- `wav-g711-mulaw-extensible.wav` SHA-256: `8fe141897fb4148d4568cc41bbc3464b10052a1041c759c74620f173199cc499`
- `wav-g711-mulaw.pcm` SHA-256: `8ceb8b3749bf4a8d5bc598cf4de62e082b7681183c710425e8dbd806ebfa512f`
- `wav-g711-mulaw.wav` SHA-256: `609eddd60c9b91cf9d84755365af26551ef6b5555a3d07b7abdd21376281e7d6`
- License: same as this repository.

`flac-stereo-44100.oga` is the same synthetic lossless track as the shared
`flac-stereo-44100.flac`, remuxed into Ogg without re-encoding by PyAV 17.1.0
and libavformat 62.12.101. It carries the same licence as the original fixture.

`vorbis-stereo-44100.ogg` and `vorbis-transient-44100.ogg` are one-second Ogg Vorbis files generated
for this repository with the FFmpeg libraries bundled by PyAV 17.1.0 (libavformat 62.12, native
`vorbis` encoder). The first input is a synthetic 440 Hz left and 660 Hz right sine pair at amplitude
0.18 with a 512-sample attack; the second is seeded noise with eight clicks a second, which makes the
encoder use every window shape. `vorbis-mono-48000.ogg`, `vorbis-5.1-48000.ogg`, and
`vorbis-8ch-48000.ogg` are half-second streams generated with FFmpeg 7.1.5 and its `libvorbis`
encoder. The mono input is a 440 Hz sine; the multichannel inputs use distinct 300, 400, 500, 600,
700, 800, 900, and 1000 Hz sine waves at amplitude 0.18, in WAVE speaker order for each layout.
These files contain no third-party recording. The `.pcm` file beside each one is interleaved 16-bit
PCM decoded by libvorbis 1.3.7, the reference implementation of the format. The 5.1 and 8-channel
references are reordered from Vorbis channel order into WAVE order. FFmpeg's native decoder disagrees
with libvorbis on the coupled channel of the stereo streams. FFmpeg and libvorbis generated only the
fixtures and are not build or runtime dependencies.
- `vorbis-stereo-44100.ogg` SHA-256: `a2c28fe27f60c5e899d269f6ff9641cb05f8d7b4e92c8f0201abd29463f9a63f`
- `vorbis-transient-44100.ogg` SHA-256: `8605a8cdd727f53faf993add7c7f45c1d2acb499506f9186b5123ed75b422c5f`
- `vorbis-5.1-48000.ogg` SHA-256: `1e4143ac14529a9d8fc14a82f09ef6726ef7441f63384536a6d1663cd47dfa20`
- `vorbis-5.1-48000.pcm` SHA-256: `258a0fb4803027aca04df2e3eddb66972403fc8eebefa5303decc85895163f00`
- `vorbis-mono-48000.ogg` SHA-256: `79c54e4841c6435c637dc2d0fa5ac02d71774da4db5963ea624edf8310abb48f`
- `vorbis-mono-48000.pcm` SHA-256: `b13c8faa41ee4613693560aeee8f8d25b9c192ebf1d786408462a1e4a555841f`
- `vorbis-8ch-48000.ogg` SHA-256: `43294b77936f660cf900e7602b4b44e2030e23483b7b3a6806f7546c5f567292`
- `vorbis-8ch-48000.pcm` SHA-256: `bf5fa675368e9731efbb088b827ab0ea417ff13c45638187df72d2d369769729`
- License: same as this repository.


`vorbis-6.1-continued-48000.ogg` contains 16,003 frames of synthetic, distinct speaker tones
with short seeded noise bursts in 6.1 WAVE order. FFmpeg 7.1.5 and its `libvorbis` encoder
produced the stream at quality 6. The first audio packet was then split across two Ogg
pages without changing its data. The packet windows include short blocks and all four
long-block window shapes. The accompanying `.pcm` stores 16-bit samples decoded by
libvorbis 1.3.7 and reordered into WAVE speaker order.
- `vorbis-6.1-continued-48000.ogg` SHA-256: `e3210b2183debc9d8f65f3c75463c30a766e72541e30f3bacd02fb4e68ae7a1d`
- `vorbis-6.1-continued-48000.pcm` SHA-256: `bb99ddbd3fb2a6421e75ba8cbb14c209627bfb7f77d3751347c31be0b35bf05f`
- License: same as this repository.


`vorbis-floor0-5.1-48000.ogg` was generated for this repository from the Vorbis I packet
definitions. It contains 3,405 synthetic 5.1 frames with odd and even Floor 0 LSP orders,
short and long blocks, distinct channel amplitudes and intermittent silence.
The `.pcm` reference is interleaved signed 16-bit PCM decoded by libvorbis 1.3.7
and reordered into WAVE speaker order.
- `vorbis-floor0-5.1-48000.ogg` SHA-256: `fae0f16091c3eb753668bfbbf81c11ff40d67d8720b946cebc0a661a34e981b3`
- `vorbis-floor0-5.1-48000.pcm` SHA-256: `144f3eceae443ce661c69bee900bf3f57a6daf8849535cb2c1d68392b2b414d7`
- License: same as this repository.


`opus-stereo-48000.opus`, `opus-mono-silk.opus`, `opus-stereo-hybrid.opus`, and
`opus-transient-48000.opus` are one-second Ogg Opus files generated for this repository with the
FFmpeg libraries bundled by PyAV 17.1.0 (libavformat 62.12, `libopus` encoder). The first is the
synthetic 440 Hz left and 660 Hz right sine pair at 96 kb/s, which the encoder codes as CELT; the
second is a 300 Hz mono tone at 12 kb/s in the voice application, which it codes as SILK; the third
is the sine pair at 32 kb/s in the voice application, which it codes as hybrid frames that switch
to CELT and back; the fourth is the seeded noise with eight clicks a second in 10 ms frames at
128 kb/s. They contain no third-party recording. The `.pcm` file beside each one is the interleaved
16-bit PCM libopus 1.5.x decodes from it through FFmpeg, the reference implementation of the
format. FFmpeg and libopus generated only the fixtures and are not build or runtime dependencies.
- `opus-stereo-48000.opus` SHA-256: `e8b0d77b92526228bea7d76ddfd67b46e8f67ad13c21598210d9d550f82ebf69`
- `opus-mono-silk.opus` SHA-256: `1da049c423881c70df30ef93c5388429f951663d74640ec690f7b05fdbebd723`
- `opus-stereo-hybrid.opus` SHA-256: `46a38b2e33b943ad20f313d2cdc331c6026da67f49da537d90495c9a1c183cf1`
- `opus-transient-48000.opus` SHA-256: `330464417a632d26350ab67648ebf86a7672c8b1ed6a3a5c0e470936d7806e9e`

`opus-mono-celt-48000.opus` is a ten-second synthetic 997 Hz mono sine at 48 kHz, encoded with
FFmpeg 7.1.5 and libopus at 64 kb/s with 20 ms frames. Its first audio packet uses CELT-only
configuration 31. The interleaved S16LE PCM reference was decoded by FFmpeg 9.1 with libopus.
It contains no third-party recording; both tools are used only to make the fixture and reference.
- `opus-mono-celt-48000.opus` SHA-256: `182fce6ebf24e1cd0e1e97d66b022efe3f55bf2dccfdf9bc1e98a8457bce5bd5` (107,584 bytes)
- `opus-mono-celt-48000.pcm` SHA-256: `e691d0a60c6e52e2ff1ee73f8e52dba4f9610752d4062e4b333415dca730e315` (960,000 bytes)
- License: same as this repository; synthetic source, no third-party recording.

`opus-5.1-mapping-family1.opus` is a one-second synthetic six-channel stream at 48 kHz. Each
channel carries a distinct tone; FFmpeg 7.1.5 with libopus encodes it at 256 kb/s using the
standard Opus mapping family 1 header (four streams, two coupled streams, mapping `[0, 4, 1, 2,
3, 5]`). `opus-5.1-mapping-family1-8000.pcm` holds the first 8,000 audible frames as FFmpeg 6.1.1 with
libopus 1.4 decodes them to interleaved PCM16.
- `opus-5.1-mapping-family1.opus` SHA-256: `468d6385cf6dcdc6281ffb4a3eb1a40c87cc969f6d9e73447e63ba7c3014b724` (44,549 bytes)
- `opus-5.1-mapping-family1-8000.pcm` SHA-256: `a21d1f4678dde59ddf336daa5f2890d5650f1f78ead65b532f76cb3447e866cf` (96,000 bytes)
- License: same as this repository; synthetic source, no third-party recording.

`opus-mono-silk-plus6db.opus` is the synthetic mono SILK fixture `opus-mono-silk.opus` with its
OpusHead output gain changed to +6 dB (Q8 value 1536); the Ogg page checksum was recomputed and
all audio packets are unchanged. The accompanying interleaved PCM16 reference was decoded by
libopus 1.5.2 directly: create a 48 kHz mono decoder, set `OPUS_SET_GAIN` (request 4034) to Q8
1536, decode the Ogg audio packets, discard the 312 preskip frames, and retain the following
48,000 frames. This matches the base fixture's direct libopus S16 decode path.

- `opus-mono-silk-plus6db.opus` SHA-256: `ec54c81493c43f0f34d877548a991077dbd1b3284999ce94934697e6183711b9`
- `opus-mono-silk-plus6db.pcm` SHA-256: `df12cc34f53dd80cd58da108b30ef15ba195326ff98cc6c6fa4871107354d4ab`
- License: same as this repository.

`opus-voip-16k-mono-plus6db.opus` is derived from the synthetic 12-second
`opus-voip-16k-mono.opus` fixture. Its OpusHead Q8 output gain is +6 dB (1536); the Ogg page
checksum is recomputed and audio packets are unchanged. The PCM16 reference was decoded by
libopus 1.5.2 using a 48 kHz mono decoder and `OPUS_SET_GAIN` (request 4034) set to 1536. After
discarding the 312 preskip frames, all 576,000 output frames match byte-for-byte; FFmpeg 7.1.5
with `-c:a libopus` produces the same output.

- `opus-voip-16k-mono-plus6db.opus` SHA-256: `631b2c4cc6a9341000bc63782394060b9d93de85dbc175adf3e612fa5719b8cb` (19,274 bytes)
- `opus-voip-16k-mono-plus6db.pcm` SHA-256: `bc8456ca7d917926fd0982de0eeb52a41294656bca63cddadb18769f06421365` (1,152,000 bytes)
- License: same as this repository; synthetic source, no third-party recording.

## IEEE Float64 WAVE

`wav-float64.wav` and `wav-float64-extensible.wav` are synthetic 48 kHz stereo files containing
8 frames. Both files use the same finite values on the PCM16 quantization grid, including
signed zero and samples that saturate. The extensible header uses the standard IEEE float
subformat and the stereo speaker mask 0x3. FFmpeg 9.1 (source `74e4393595cf2b5857f0da925c4e0dd74ea306e5`)
produces the same interleaved S16LE reference from both headers.

`wav-float64-edge-values.wav` is an 11-frame stereo fixture. It exercises truncation on either
side of the first nonzero PCM16 value, saturation of finite extremes and infinities, quiet and
signaling NaNs, and the smallest positive and negative subnormals. Its expected PCM is defined
in the Float64 conversion test.

- `wav-float64-edge-values.wav` SHA-256: `e376de0ed1a95e290fe729ad23c5c56b3a46e226c2122f38913ffeb8eaa94c1b`
- `wav-float64-extensible.wav` SHA-256: `084ef6a006b6ce561239e0052eabbe70f9826b487a709bda8c2a5794cb0c75bc`
- `wav-float64.pcm` SHA-256: `793427fdcc86fb43aa4f6caa6864828cac2f93726f2f3c48c357747d153d1756`
- `wav-float64.wav` SHA-256: `42c62c2e82642e26fdc5d573ae3d2a67504cf5bddde65a961b2d9b9eb718c0fd`

## Vorbis three-channel order mapping

`vorbis-3ch-remap-48000.ogg` contains 16,003 synthetic 48 kHz 3.0 frames with distinct FL, FR,
and FC tones plus two seeded-noise bursts. FFmpeg 7.1.5 with libvorbis 1.3.7 generated it at
quality 6. The interleaved S16 reference was decoded by FFmpeg 7.1.5's native Vorbis decoder
with the 3.0 channel layout preserved. The test verifies the `0x0007` WAVE speaker mask and
that Vorbis FL, FC, FR channel order is exposed as FL, FR, FC. No third-party recordings are used.

- `vorbis-3ch-remap-48000.ogg` SHA-256: `eb9d44f662e1b5c968310ec193c5a2064aa34aad38334f87227c03b3a20a8db4`
- `vorbis-3ch-remap-48000.pcm` SHA-256: `03974486fdfe575796b58b6e5f8d2d9ea0a418102ef3f6328cf7319e6d3d747a`
- License: same as this repository; synthetic source, no third-party recording.

## Vorbis quad channel order

`vorbis-quad-48000.ogg` contains 16,003 synthetic 48 kHz quad frames with distinct FL, FR, BL,
and BR signals and seeded noise bursts. FFmpeg 7.1.5 with libvorbis 1.3.7 generated it at quality
6; the S16 reference was decoded by FFmpeg's native Vorbis decoder while preserving the quad layout.
The test verifies the `0x0033` WAVE speaker mask, channel order, and all samples. No third-party
recordings are used.

- `vorbis-quad-48000.ogg` SHA-256: `6b26d5fe4dd5a6267cace5f0052c372a64e1e05a90ec52e7a8e8584d1a5d773e`
- `vorbis-quad-48000.pcm` SHA-256: `2dfa36b99b6dc1262245266f04dcac157fe4a6bc49212e8f261052f2364d0bed`
- License: same as this repository; synthetic source, no third-party recording.

## Vorbis five-channel order mapping

`vorbis-5ch-remap-48000.ogg` contains 16,003 synthetic 48 kHz 5.0 frames with distinct FL, FR,
FC, BL, and BR tones plus seeded noise bursts. FFmpeg 7.1.5 with libvorbis 1.3.7 generated it
at quality 6; FFmpeg's native Vorbis decoder created the S16 reference with the 5.0 layout intact.
The test verifies the `0x0037` WAVE speaker mask, channel order, and all samples. No third-party
recordings are used.

- `vorbis-5ch-remap-48000.ogg` SHA-256: `50838e6541c1c084b81afb5675ff33447ff60e50c82b0b11bf90c7b3fa92a628`
- `vorbis-5ch-remap-48000.pcm` SHA-256: `83ab2b38299e473a7afb4fc6a7cddce782b51982917b38082ac98919e8c709f1`
- License: same as this repository; synthetic source, no third-party recording.

The `mp2-*` files are one second of synthetic sweeps and noise, encoded by FFmpeg 6.1.1. Together
they use every bit allocation table of Layer II, and intensity stereo. The `.pcm` files are
FFmpeg's decode to interleaved little-endian PCM16. The source is

```sh
ffmpeg -f lavfi -i "aevalsrc='0.35*sin(2*PI*(300*t+900*t*t))+0.12*sin(2*PI*5200*t)+0.05*random(0)|0.3*sin(2*PI*(700*t+400*t*t))*abs(sin(3*PI*t))+0.08*random(1)':s=48000:d=1" \
  -c:a pcm_s16le source.wav
```

| Local file | How it was written | SHA-256 |
| --- | --- | --- |
| `mp2-joint-48000.mp2` | `-ac 2 -c:a libtwolame -b:a 128k -mode joint_stereo` | `ee90ca9496d182a5b5e78c493bc50f7f7021d5f557f382d3aa9c1507444cbee5` |
| `mp2-joint-48000.pcm` | FFmpeg's decode | `1085527df72c1cce942c21bbb211cb70e0a0d106d72e081476c39a2c97fd835a` |
| `mp2-stereo-44100.mp2` | `-ar 44100 -ac 2 -c:a mp2 -b:a 256k` | `f110323c4acd832aeff99cd6d4224426ebad1f8c7434a6e9e14d4fbf0b780f67` |
| `mp2-stereo-44100.pcm` | FFmpeg's decode | `a4a0b1103fb1a75aca0e4b362f38857947280331fe28604e415f2b76cbacbb6a` |
| `mp2-mono-32000.mp2` | `-ar 32000 -ac 1 -c:a mp2 -b:a 48k` | `e2f19e36d90fccfa41f740ac0f91ebd40d12ea4d249901f3b3ab5db574b25e66` |
| `mp2-mono-32000.pcm` | FFmpeg's decode | `67ba089bac053385d0980c1df71ea24ffab6712939660dfe585d4f9ee9554ec2` |
| `mp2-mono-48000.mp2` | `-ac 1 -c:a libtwolame -b:a 48k` | `f9b208b3bfe5d2b7ce78e3718a9fa5e96da94f9e6fa4bd6209953618e1c2952d` |
| `mp2-mono-48000.pcm` | FFmpeg's decode | `752876cee0a5bf5d11fbe13cb520250f33e84f94f79dcde6df3508017ea3e208` |
| `mp2-stereo-24000.mp2` | `-ar 24000 -ac 2 -c:a mp2 -b:a 64k` | `dd26f6e713b258e5325fead395a5b70efc8f7d57cfda0b30762162428e1ec179` |
| `mp2-stereo-24000.pcm` | FFmpeg's decode | `7a135e5683936700acd2633beb400f016bbfd843eb57bd530b981701a7d4c144` |
| `mp2-joint-22050.mp2` | `-ar 22050 -ac 2 -c:a libtwolame -b:a 48k -mode joint_stereo` | `4aab5496fc9c265155e135dd4529bf24ecd4029b54b54e083cf52925c13b3af3` |
| `mp2-joint-22050.pcm` | FFmpeg's decode | `1d4849ab030fc05265bd3d405afb278763723211547557846600b4fd23cc385f` |

- License: same as this repository.

## ALAC and QuickTime IMA ADPCM packets

A `.packets` file holds a decoder configuration, then every packet of one stream, each behind its
big-endian 32-bit size. The packets come from QuickTime files that FFmpeg 6.1.1 (`-bitexact`,
encoders `alac` and `adpcm_ima_qt`) wrote from synthetic sums of two sines for each channel, with a
low noise and silent spans (`stereo`, `6ch`, `8ch`), very quiet bursts between runs of zeros
(`quiet16`), or white noise, which ALAC stores verbatim (`noise16`, `imaqt-mono`). `alac-stereo24`
is a 24-bit stream, which sends its low byte apart. The channels are 5.1 and 7.1 wide in WAVE order.
The matching `.pcm` files are the same packets decoded by FFmpeg to interleaved PCM16. The 16-bit
ALAC references are also equal to the PCM that was encoded.

- `alac-stereo16.packets` SHA-256: `a66f63a6964eaa9a2e0f344abd293a540231373f95aa87c158439b27b33e3ee7` (12,021 bytes)
- `alac-stereo16.pcm` SHA-256: `01f21f424cc4cc2451143eff4b2a988d0db74c8e3aa13126a9c5b5fdb19418f1` (20,000 bytes)
- `alac-quiet16.packets` SHA-256: `13daabb41d2ee089f52e9353dc14d9af0e75d59d1ad489a025a17d9c1021a4eb` (1,385 bytes)
- `alac-quiet16.pcm` SHA-256: `83dfe5f1096a5c71af5eef6a93d31ec137cc488e6c0460034449f245b2824375` (20,000 bytes)
- `alac-noise16.packets` SHA-256: `2d73b52635973ca1fd0f52b7ce0ba2c4dac0198ea87807b51a884739345bc57c` (9,048 bytes)
- `alac-noise16.pcm` SHA-256: `aae9df9aa1313994d3daa1523bc7b9a52d7afcef1bb5c1519671cb629c06cd4f` (9,000 bytes)
- `alac-stereo24.packets` SHA-256: `a5a23e9d59266781676a8677b170e71e8124eb4901eb077ef8c43968621dfdca` (19,862 bytes)
- `alac-stereo24.pcm` SHA-256: `e8d9cd8c8ab4b297c6b51238a6b6fdbdff69968cd9fd2a5b39cee5f6c656e340` (18,000 bytes)
- `alac-6ch.packets` SHA-256: `578b272d58b017e6f416823cf8e783f268f4c99cc3a504bfd92ffec872601aeb` (9,427 bytes)
- `alac-6ch.pcm` SHA-256: `534d70c5b672c555f304da64123e72766b2030279c763454050820e7cda46c05` (14,400 bytes)
- `alac-8ch.packets` SHA-256: `3fdf97ab187219d3ba61e2196f54852e96e1b757228d171a88dc5328289e7c65` (10,803 bytes)
- `alac-8ch.pcm` SHA-256: `6c97dac812ca476dbddf6011d6f96e4aca06ffa8bb3cbc73f5c2428647330102` (16,000 bytes)
- `imaqt-mono.packets` SHA-256: `eb92b9b5329b460f1afb3f843d0c711f3860de8e779a44a07e3f0d45b0c61c2c` (2,702 bytes)
- `imaqt-mono.pcm` SHA-256: `75859fc27a7b18a53078379c1942dbaed204122e780af604949f662882fedcdc` (9,088 bytes)
- `imaqt-stereo.packets` SHA-256: `7d7d617b89c624af2ec77a4a2b8614828f3438ca5d07a42767d0fe88266cb353` (5,692 bytes)
- `imaqt-stereo.pcm` SHA-256: `f73a5980bebdd7a8ab96db7be2960ea10a1dc42285925332b2672e24f6919b9f` (20,224 bytes)
- License: same as this repository; synthetic source, no third-party recording.

## Matroska sound

Packets of other fixtures, copied by FFmpeg 6.1.1 (`-c copy -bitexact -fflags +bitexact`) into
Matroska files without a picture track.

| Fixture | Packets of | SHA-256 |
| --- | --- | --- |
| `flac-stereo-44100.mka` | `flac-stereo-44100.flac` | `2cde454d1f8d79ba8d747b9f2561ff6be6e93efe3b8d60a15b1daac1b266f8e7` |
| `opus-stereo-48000.mka` | `opus-stereo-48000.opus` | `bec80d8c6fbb1e11cf59e75000ed7a4047d697a341cf1d57148df02240f90eaa` |
| `mp3-and-default-dts.mka` | `mp3-stereo-44100.mp3`, then `dts-stereo-44100.dts` as the default track | `55b7bc740fc29960769d65cbb4aa08e0f4ea64d882a678178200b0d0955ac268` |
| `eac3-7.1-short-frames-48000.mka` | `eac3-7.1-48000.eac3`, with three frames of two blocks in each Matroska block | `fba273f0e6b575caa9714099c0385bc0af4b1162d9087ffaae0129d34c5f706d` |
| `eac3-7.1-zlib-48000.mka` | the same, compressed with zlib by a script | `beb39ce9fec4a033c93a4c101279fb5e983e24cc79334474e7df2dfa0f60d5a9` |
| `wavpack-quad.mka` | `fate-hybrid-4.0-32bit.wv` | `5c900babf5566e607c26c493e4339c2b432d1eb24c8ee0c73594e818cf7d612b` |

- License: that of the copied fixtures.

## MP4 sound

Packets of other fixtures, copied by FFmpeg 6.1.1 (`-c copy -bitexact -f mp4`, with `-bsf:a aac_adtstoasc`
for AAC) into MP4 files without a picture track.

| Fixture | Packets of | SHA-256 |
| --- | --- | --- |
| `flac-stereo-44100.m4a` | `flac-stereo-44100.flac` | `e65751326b7462be9bf7b0b4f1281751efef7a0711975d7926a115ab3c126f96` |
| `opus-stereo-48000.m4a` | `opus-stereo-48000.opus` | `f5f2500bcd3f46f7b743a9753d66eff4dc0cb2b2a1d92cc91984a1953e96da7b` |
| `vorbis-stereo-44100.m4a` | `vorbis-stereo-44100.ogg` | `0d947d1ac709f8d21ac411997914e9c5247f65e1f0250dd50f7b7b0080c42d44` |
| `dts-stereo-44100.m4a` | `dts-stereo-44100.dts` | `71eee085fb0c98207a3f228b02f5fa86562b06bda105cbf4ac5a174da4abc849` |
| `eac3-mixed-blocks-48000.m4a` | `eac3-mixed-blocks-48000.eac3` | `b35552e64907a75ca53be299d38f18fbff21d437762efe93d7d3226a28bd3fd1` |
| `eac3-7.1-fragments-48000.m4a` | `eac3-7.1-48000.eac3`, in movie fragments (`-movflags +delay_moov+frag_keyframe+default_base_moof -frag_duration 30000`) | `db66e142a3ad6e3382de98bb17c55bc02f0ef312b024a600414caeef51dbcdd0` |
| `he-aac-v1-stereo-44100.m4a` | `he-aac-v1-stereo-44100.aac` | `da0ead02ce0064a9a87d81544b78425b37e20648c305ec2e6aa647e74fdab49d` |
| `disabled-eac3-and-he-aac.m4a` | `eac3-mixed-blocks-48000.eac3` in a disabled track, then `he-aac-v1-stereo-44100.aac` | `b5cba759c965faccf4dd8242722f44cf06297d7dcf59e976402d9afd9d111fc3` |
| `alac-stereo-44100.m4a` | the first 9,000 sample frames of `flac-stereo-44100.flac`, coded again by FFmpeg as ALAC (`-f ipod`, which writes the brand of sound files) | `eb4532f7be773fcc6ceca03938921519a1e7a1aed3ba439b5349d0ca97a69e49` |

- License: that of the copied fixtures.

## WavPack

FFmpeg 6.1.1 (`-c:a wavpack -bitexact -fflags +bitexact`) wrote the `wavpack-` files from synthetic sums of
two sines for each channel with a low noise. The `fate-` files are the first blocks of samples of the
FFmpeg FATE suite, <https://fate-suite.ffmpeg.org/wavpack/>, which WavPack's own encoder wrote: the hybrid
ones are lossy without their correction file. The checksums in
`wavpack.swg` are CRC-32 values of FFmpeg's decode, reduced to PCM16 by dropping the low bits.

| Fixture | Source | SHA-256 |
| --- | --- | --- |
| `wavpack-stereo-44100.wv` | 16 bits, `-frame_size 3000 -compression_level 2` | `c333224082079e9565ca92251681fa097579925b791097dd4e47adb4a854a813` |
| `wavpack-mono8-22050.wv` | 8 bits, `-frame_size 2500` | `249372f56252817b589b568efceff4e73d3929a6f31eee24ab9d1244f924f8be` |
| `wavpack-stereo24-96000.wv` | 24 bits in 32, `-frame_size 3000 -compression_level 1` | `164c03dac75782a089b86d71a124147ef73452fec186f48b06bde9a62e8460f0` |
| `wavpack-float-48000.wv` | 32-bit float with a silent span, `-frame_size 3000` | `1a6e0e8040efeed64ad29a8875aec7d42ccc45ef0e80fb238fb434004c929c4d` |
| `wavpack-false-stereo-48000.wv` | 16 bits, both channels the same, `-frame_size 3000` | `802213b1b304b505bd8ff712a4a895a3cf6c2ac5b67161c0d27f2a3940e9fa23` |
| `fate-false-stereo.wv` | first block of `special/false_stereo.wv` | `d97bec76dfc441d2a77526c4049d28e4e5350ed327f7c1bf03cc3f8e6baaa4fb` |
| `fate-hybrid-clipping.wv` | first block of `special/clipping.wv` | `eb7ebeb80cde9455e4bcf4ab57a70add0ffc674709820f8578c7218a53fb45b8` |
| `fate-hybrid-float.wv` | first block of `lossy/2.0_32-bit_float.wv` | `e30d8f02a7340d2920c47e68fc86916cf535e12e342c199827e08f7d27f9301a` |
| `fate-hybrid-4.0-32bit.wv` | first three blocks, one packet, of `lossy/4.0_32-bit_int.wv` | `f2577992edf2f18f0414555d433955711659b2420939f358a9e5b480ff2472e0` |

- License: the `wavpack-` files have that of this repository; the others are FATE samples, kept as short excerpts for tests.

## Monkey's Audio

A script written for these tests, which shares no code with Monkey's Audio, coded the `ape-` files as
version 3.99 from synthetic sums of two sines for each channel with a low noise, or from white noise. FFmpeg
6.1.1 decodes them to the samples that were coded, and finds the checksum of every frame right. The
`fate-` files are samples of the FFmpeg FATE suite, <https://fate-suite.ffmpeg.org/lossless-audio/>, which
Monkey's Audio wrote. The sums of their predictions leave 32 bits, and all but the `older` one come from
writers that keep them in 64. The checksums in `ape.swg` are CRC-32 values of the samples, reduced to PCM16
by dropping the low bits.

| Fixture | Source | SHA-256 |
| --- | --- | --- |
| `ape-fast-stereo-44100.ape` | 16 bits, level 1000 | `b25b3f2fe63bf06a73723dd30874e14a4c246e3b1a12962922140bef2fd9de69` |
| `ape-normal-stereo-44100.ape` | 16 bits, level 2000 | `ec2078511670a6d885b9a47357203601018383c3dcb31310143df1f1959a581d` |
| `ape-high-mono-48000.ape` | 16 bits, level 3000 | `8f39d311e5256d36c6593b57905981ecbab07bef8a01a2da1af7c5b68e2a718b` |
| `ape-extra-high-stereo8-22050.ape` | 8 bits, level 4000 | `0ea0409501730dc29abfde8b8f6bee9cfaeac632336e2c9b44bd0e88ff8b15f6` |
| `ape-insane-silences-44100.ape` | 16 bits, level 5000: silent, equal-channel, and one-channel frames | `3bad2147824248f0bcc8cbc4fa1579012c75c29e5c0a24087dc623eb25954a1d` |
| `ape-normal-noise-44100.ape` | 16 bits, level 2000: white noise at full scale | `6d08873c9796ef0289a8d987eeed0a25768fddbe0840d5363fb13916ca4fe21b` |
| `fate-24bit-stereo.ape` | `24bit-interim-stereo.ape` whole | `70ed46104f583b37ae683405d0c06eb7cd58ad6cdb16d364d5d662b63f87d3b9` |
| `fate-24bit-mono.ape` | `24bit-interim-mono-continuation.ape` whole | `e7be00a57976b5932f37f3b4134b00a6fc4ca077e19a9039963e61e7b23cef62` |
| `fate-24bit-mono-fast.ape` | `24bit-interim-mono-fast.ape` whole | `bb2a4c1e7f14d7f9f286304f39bcfc206606e87d78179f561a1b94eb3e2db550` |
| `fate-24bit-mono-older.ape` | `sine-24bit-mono-mac1326-c5000.ape` whole | `264da3bd2b3fba7c84100aae472a291c9f26fa8b0feec1609e3abc1c39719ecc` |

- License: the `ape-` files have that of this repository; the others are FATE samples, kept for tests.

## AAC 7.1 and Core Audio Opus

`aac-7.1-48000.aac` contains 6,000 frames of eight sines, one in each channel, that FFmpeg 6.1.1 encoded. The ADTS
headers state channel configuration 7, which FFmpeg uses for front, side and back pairs:

```
ffmpeg -f lavfi -i "aevalsrc=0.1*sin(2*PI*300*t)|0.2*sin(2*PI*400*t)|0.3*sin(2*PI*500*t)|0.3*sin(2*PI*60*t)|\
0.1*sin(2*PI*700*t)|0.2*sin(2*PI*800*t)|0.3*sin(2*PI*900*t)|0.15*sin(2*PI*1100*t):s=48000:c=7.1" \
  -af atrim=end_sample=6000 -c:a aac -b:a 256k -bitexact aac-7.1-48000.aac
```

`opus-4.0-48000.caf` contains 9,000 frames of four sines at 300, 440, 660 and 1,000 Hz. FFmpeg 6.1.1 encoded each as
a mono stream of 32 kbit/s, and a script joined their packets as Apple's encoder does for channels without a
place: the size of each in two bytes, then the packet.

- `aac-7.1-48000.aac` SHA-256: `e3447e706acc6e0c79d161af92784f0ebb9dc7a3578d684e910fcdaa1b231227`
- `opus-4.0-48000.caf` SHA-256: `1cfcf27c6037ecc08dd6589ce0240b88ccff4642c04c70178b8644701478ee6c`
- License: same as this repository.

## Sound indexed by chunk

FFmpeg 6.1.1 wrote these files (`-bitexact`) from computed samples at 8,000 Hz; same license as this repository. Those of
six channels hold `(channel + 1) * 4000 + 5 * frame` in 600 sample frames, and the test changes the layout that they state.
The stereo PCM ones hold a rising and a falling line in 300 sample frames, and the ADPCM ones a tone of 300 Hz and one of
500 Hz in 5,000. The `faststart` one is mono, with 10,000 bytes that count from 0 to 250. Names that start with `quicktime` are of the `mov` muxer, and the fragments have 20 ms
(`-movflags frag_keyframe+empty_moov+default_base_moof -frag_duration 20000`).

| File | SHA-256 |
| --- | --- |
| `pcm-f32le-5.1-fragments.m4a` | `ef5e76dea803632fabb1b8e882e81fcd2c64068eeaafc1cd293bc2992c7a7ee1` |
| `pcm-s16le-5.1.m4a` | `d91498eb5d384b7382e9bd98052f8702fd7b12e9c8632491576328bec6791277` |
| `quicktime-adpcm-ima-qt.m4a` | `a0713978d98616a7cf2702273936b75339bdcd9173059be656b508727989cc32` |
| `quicktime-adpcm-ima-wav.m4a` | `ed72d8e672d2dbf5d119d0e53370298679c7077aac5b7f57028e77a6731152b7` |
| `quicktime-adpcm-ms.m4a` | `85eef9218cd26a8a6c8973dfe628238cac86249804ad8a972291173e0c94a8d1` |
| `quicktime-pcm-alaw.m4a` | `e02fcfe472f5f39feadfbea5d6e127af610a4555e9c26ea27072d6d69bc70521` |
| `quicktime-pcm-f32be.m4a` | `61e7e155a18ebcffe36caf2fe960c951b635b0d3382e74e7d241329f430f0415` |
| `quicktime-pcm-f64le.m4a` | `8b7b89b774837a599b43c1f70014a45443ca4e0c5bee0c8b5332083a0d2d7da3` |
| `quicktime-pcm-mulaw.m4a` | `7c73c80cc056ab642c3b5473f02e754943b2c4011584bb85683acbf8ab0e402b` |
| `quicktime-pcm-s16be.m4a` | `bb6b89901e4491341439515501ee5402420c3f8d1d8e95048d734b9208d6234c` |
| `quicktime-pcm-s16le.m4a` | `bd696921073f2f991a803225270d2a6fc39bf6bb6d5adf6961170424ec5be0a7` |
| `quicktime-pcm-s24be-5.1.m4a` | `df065b09612d66f833a8bed1a693e42b20d20ecdb38a5929211548f2bed206f4` |
| `quicktime-pcm-s24be.m4a` | `cbfc65402135b5ee7489b56a41a0db84b33f3c1b640e19957f98146695820575` |
| `quicktime-pcm-s24le.m4a` | `b70683781c0cd886af0532764e8c0ca476c08a4d67ab3cdecd762382c1ad3756` |
| `quicktime-pcm-s32be.m4a` | `6fcaff6ba765f915d8c262d43b2fc4d49417f74d74f8ac77e5e64d88da659018` |
| `quicktime-pcm-s8.m4a` | `495bf385831b2a635fd1077162c516b60dca0ebdc1c30b37cc05644758b6d1e2` |
| `quicktime-pcm-u8-faststart.m4a` | `3bb019f81d573414b860426e1c4037c2f68c5fd9a2bbba3f41347b6d0aa02948` |
| `quicktime-pcm-u8.m4a` | `37c03ae1c85b5e365b09c9be007d2a411effbbb6d44ded6274c818bde922789c` |
| `caf/pcm-s16be-5.1.caf` | `24ed6e334cf52abc79c7ddfe682626ba83a3fbeaf3be8bc7d2582d0cfa06ba6b` |

## Sound of more than 16 bits

These files hold 4,096 synthetic stereo frames: a sine at 440 Hz and one at 660 Hz, both at 80 percent of full scale,
with a noise of 40 steps that reaches the lowest bits. FFmpeg 6.1.1 coded them, and decodes them to the samples that
were coded. The checksums in `precise.swg` are CRC-32 values of the Float32 samples that FFmpeg gives, except for the
24-bit mono files of Monkey's Audio, which that version does not decode right, and the DTS-HD files, whose references
are described above. License: same as this repository.

| Fixture | Content | SHA-256 |
| --- | --- | --- |
| `alac-stereo24-96000.m4a` | 24 bits, ALAC | `3881ffde9034797a514d394477992f5cb3d8f9b4bb6c24372310d67d2991565b` |
| `flac-stereo24-96000.oga` | the same samples, FLAC | `ac850e1c9d86ea6a05fadf6569874e95631cd51ec5930b9f17751c233a20a1dd` |
| `wavpack-stereo32-48000.wv` | 32 bits, WavPack | `161b37068cb872478b79c91ec80d2e30073627201080b0134f56799700e816f6` |
