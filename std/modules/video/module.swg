/*
Video reads and writes timed sequences of [[Pixel.Image]] frames. File-backed AVI, ISO-BMFF,
Matroska, FLV, ASF, MXF, and MPEG program and transport stream readers also expose streamed sound tracks through
[[Audio.SoundFile]], and Matroska and ISO-BMFF readers expose timed text through [[Video.Subtitle.Track]].
Standalone subtitle documents use the same track and cue model. Subtitles stored as pictures come
from Matroska, ISO-BMFF, program stream and transport stream readers through [[Video.Subtitle.PictureTrack]].

Reading and writing are streamed: [[Video.Reader]] opens a stream by reading its
metadata and decodes one frame at a time, and [[Video.Writer]] encodes one frame
at a time into its destination. Encoded media payloads remain in their source;
indexed containers retain compact sample tables while decoding keeps only the
active picture, codec references, and bounded audio buffers. [[Video.Clip]] is
the other half of the picture — the frames a program builds in memory before
encoding them. [[Video.Timebase]] converts absolute timestamps between integer media clocks,
including nanosecond capture timestamps and video or audio track ticks, without cumulative
rounding.

For H.264 and H.265, [[Video.Reader.width]] and [[Video.Reader.height]] describe stored pixels,
while [[Video.Reader.displayWidth]] and [[Video.Reader.displayHeight]] include the sample aspect
ratio carried by codec metadata or the container. Matroska track display geometry takes priority
over codec metadata; ISO-BMFF `pasp` takes priority over codec metadata.

```swag
#import("video")

using Video

let rate  = try FrameRate.create(24, 1)
var clip  = try Clip.create(320, 180, rate)
let frame = Pixel.Image.create(320, 180, .RGB8)
try clip.addFrame(frame)
try clip.save("preview.y4m")

var reader = try Reader.open("preview.y4m")
var picture: Pixel.Image
for index in reader.frameCount()
{
    try reader.decodeFrameInto(ref picture, index)
}
```

A format is a codec registered against [[Video.IDecoder]] and [[Video.IEncoder]],
selected by filename extension; both read and write through [[Core.ByteSource]] and
[[Core.ByteSink]], which are what make a codec independent of files and memory alike.
The built-in formats cover these streams.

- YUV4MPEG2 (`.y4m`) reads progressive 8-bit monochrome, 4:1:1, 4:2:0, 4:2:2 and 4:4:4
  YCbCr frames, reports display geometry from valid sample aspect tags, and writes 4:1:1, 4:2:0,
  4:2:2, or 4:4:4 frames. [[Video.Reader.decodeFramePlanesInto]] preserves the stored
  samples of 4:2:0, 4:2:2 and 4:4:4 frames with their range and the BT.601 matrix.
  The planar layout does not carry chroma siting. Monochrome frames use neutral 4:2:0
  chroma planes. Use RGB output for 4:1:1. The format stores each frame uncompressed.
- AVI (`.avi`) reads Motion JPEG, MPEG-1, MPEG-2, MPEG-4 Part 2, H.264, H.265, and uncompressed
  RGB555 16-bit or RGB 24-/32-bit frames and exposes integer PCM and MPEG Layer II and III sound tracks. The reader follows OpenDML
  frame indexes and `RIFF AVIX` continuations. The writer emits Motion JPEG in classic AVI
  while its frames and indexes fit in one 1 GiB RIFF, then uses OpenDML continuations. The
  header reserves 4,396 bytes for the OpenDML header and a superindex that addresses up to
  256 RIFFs. Each frame must fit within one RIFF, and the total frame count is a 32-bit value.
  A coded stream states its codec through the bitmap header of the container and its setup headers
  inside the stream, and stores a bidirectional plane
  behind the plane it refers forward to, which is what this container's lack of a decoding order
  costs. The container index locates Motion JPEG and uncompressed frames directly.
  MPEG-4 Part 2 seeks to a preceding sync picture and reconstructs prediction dependencies
  through the requested frame.
  It covers the rectangular 8-bit tools of the Simple, Advanced Simple and Core profiles: quarter-sample
  and global motion, fields, data partitions and reversible codes.
- ISO-BMFF (`.mp4`, `.m4v`, and `.mov`) reads Motion JPEG, MPEG-1, MPEG-2,
  MPEG-4 Part 2, H.264, H.265, VP9, AV1, ProRes, DNxHD, and VC-1 pictures, writes
  Motion JPEG, and exposes AAC, ALAC, FLAC, Opus, Vorbis, AC-3, E-AC-3, DTS Core, and MPEG Layer II and III
  audio. Pictures play without a sound track that cannot be indexed. Classic sample
  tables and movie fragments, with any number of tracks in each fragment, carry the same codecs.
  Motion JPEG output can write a pixel aspect ratio. [[Video.Mp4.FragmentedWriter]] separately
  writes already encoded H.264 packets as bounded fragments, optionally interleaved with up to four
  AAC-LC sound tracks, and can resume after the last complete fragment of a stopped recording.
  The writer reports submitted video and audio packet counts, track end times, and completed byte
  count for recording progress and file-size limits. [[Video.Mp4.FragmentedPacketReader]] exposes their
  original compressed packets and track clocks for copying without decoding.
  [[Video.Mp4.FragmentedPacketCursor]]
  walks the same video and AAC packets one fragment at a time, keeping a bounded sample window;
  it reports each packet's fragment location and the last complete media boundary, and can start
  at a key-frame fragment located through [[Video.Mp4.FragmentedIndex]].
  [[Video.Mp4.summarizeFragmentedRecording]] scans with the same bounded memory to report track
  packet counts, decode-time endpoints, the last complete media boundary, and an interrupted tail.
  [[Video.Mp4.copyVideoRanges]] joins
  key-frame-aligned H.264 ranges into a video-only file without re-encoding;
  [[Video.Mp4.copyRanges]] also copies AAC-LC tracks, rounding cut edges to whole sound packets.
  [[Video.Mp4.planVideoTimeRanges]] expands intervals on the video decode-time clock to safe
  key-frame packet ranges for either copy operation.
  [[Video.Mp4.FragmentedIndex]] reads an
  optional final key-frame index from the file tail and locates a fragment without scanning media
  data; the cursor can seek directly to its video key frame.
  [[Video.Mp4.rebuildFragmentedIndex]] can finalize complete fragments after an interrupted
  write and rebuild that index using temporary disk storage. [[Video.Reader]] reads samples
  by scanning fragment headers and
  recovers complete fragments after an
  interrupted final write. 3GPP timed text (`tx3g`), WebVTT (`wvtt`) and TTML (`stpp`) tracks with classic
  sample tables are read at open into subtitle tracks on the picture timeline, following their
  edit lists, with the default track first. A text track whose tables are malformed or whose
  edits change its speed is left out of the list, and a damaged text sample counts as a
  discarded cue; the pictures play either way. Chapters come from every chapter track, or from the
  `chpl` list of the movie when there is none. The classic reader expands compact sample tables into direct packet
  offsets while payloads remain in the file. Exact composition timestamps are retained for
  variable-rate playback and coded display reordering.
  [[Video.H264.AnnexBAccessUnit]] converts start-code-delimited H.264 encoder output into the
  length-prefixed packets and `avcC` configuration the fragmented MP4 writer consumes.
  [[Video.Nv12Frame]] converts packed RGB images into BT.709 NV12 surfaces for a video encoder,
  and converts matching decoded 4:2:0 BT.709 planes directly without a packed RGB intermediate.
  [[Video.H264.Encoder]] produces Constrained Baseline packets from those surfaces with flat
  intra blocks, exact inter copies for small screen movements, luma and chroma residuals,
  P-skip for unchanged blocks, and PCM fallback. QP zero retains exact output; an optional
  positive QP quantizes both IDR and P-picture residuals against locally reconstructed
  neighbours and references, and predicts P pictures from blocks of 16×16 down to 8×8 samples
  moved by quarter samples. The fixed QP is not rate control.
  [[Video.Mp4.SoftwareRecording]] joins RGB-to-NV12 conversion, software H.264 and AAC encoding,
  sequential frame slots, zero through four separately encoded sound tracks, arbitrary PCM
  chunks, AAC priming when audio is present, and fragmented MP4 finalization.
  Its optional [[Video.Mp4.SoftwareVideoRateControl]] adapts per-picture QP toward an average
  video rate, starts a key frame at each scene cut, and reports the selected QP and cumulative
  H.264 packet bytes; it does not promise a fixed packet size or file size. The recording also
  reports how long its pictures take to encode and how many slots the capture missed.
  [[Video.FramePacer]] assigns monotonic capture timestamps to exact constant-rate video slots
  and reports skipped frames without retaining pictures.
- [[Video.Reader.readTracks]] lists the tracks of an ISO-BMFF, Matroska, AVI, transport or program stream
  file before it is opened, and tells which ones play. [[Video.TrackInfo.obstacle]] says why another does
  not. When this module decodes the sound of an ISO-BMFF or Matroska file and not its
  pictures, the reader opens with the sound tracks, no picture, and the codec it lacks in
  [[Video.StreamInfo.unavailablePictureCodec]].
- ISO-BMFF and Matroska readers describe every declared track ([[Video.TrackInfo]]) and chapter
  ([[Video.ChapterInfo]]). Matroska also lists attached files ([[Video.AttachmentInfo]]), read on
  demand through [[Video.Reader.readAttachment]]. A malformed chapter or attachment list is left
  out whole, and the media plays without it. An ordered Matroska edition
  plays as one timeline, in the order its chapters state, unless [[Video.Reader.open]] is asked for the
  stored order. A chapter that plays another file is listed and not played.
- An AVI, MP4 or Matroska file that a stopped copy or recording cut short plays as far as it goes. An MP4
  file needs its movie box in front of its media data for that.
- A bare MPEG-4 Part 2 stream (`.m4e`, or any other extension when its content tells) is timed by the
  clock of its own pictures.
- IVF (`.ivf`) reads the VP8, VP9, and AV1 streams the reference encoders write, with their
  timestamps. Pictures stored only as references are decoded and not counted. A last picture the
  file cuts short is left out.
- Bare AV1 streams (`.obu`, `.av1`, or any other extension when their content tells) are read in the low
  overhead form and in the form of Annex B. They play at the rate the stream states, or at 25 pictures a
  second, because they carry no timestamps.
- Flash Video (`.flv`) reads H.264, and the H.265, VP8, VP9, and AV1 pictures of Enhanced RTMP, with their AAC,
  MP3, PCM, G.711, AC-3, E-AC-3, Opus, and FLAC sound tracks. A damaged tag costs what it holds, and joined
  recordings continue on one timeline. An encrypted file is refused.
- Windows Media files (`.wmv` and `.asf`) read VC-1 and Windows Media Video 9 pictures, with their AAC, MP3, PCM,
  and AC-3 sound tracks. A Windows Media Audio track is described ([[Video.TrackInfo]]) and does not play. Older
  Windows Media Video pictures are refused, and so is a file protected by Windows Media DRM.
- Material Exchange Format (`.mxf`) reads the first picture track of an OP1a or OP-Atom file that holds MPEG-1,
  MPEG-2, MPEG-4 Part 2, H.264, VC-1, ProRes, or DNxHD, wrapped by frame, by field, or by clip, and exposes every PCM,
  AES3, and A-law sound track. In a file with exactly two tracks of one channel, those play as one stereo sound when
  they match each other. The lines that a file states around its picture, as D-10 recordings have, are left out.
  Pictures before the start of the track are decoded for the ones that need them, and not shown. A file without its
  footer plays as far as it goes. The first opening of a Windows Media file reads the headers of all its packets.
- A long Flash Video or Material Exchange Format file opens on its beginning, and the rest of it is indexed in the
  background: [[Video.Reader.isIndexing]] tells when its sound is all there. Until then
  [[Video.Reader.decodeFrameNear]] reaches a time by the keyframe list of the one, by the index tables of the other,
  or by a search in the file.
- Matroska and WebM (`.mkv`, `.webm`) read H.264, H.265, MPEG-1, MPEG-2,
  MPEG-4 Part 2, RealVideo 4, ProRes, VC-1, VP9, AV1, and
  unscaled VP8 pictures of versions 0 through 3 with stable coded dimensions and 8-bit 4:2:0
  samples. A Matroska file with sound and no picture track (`.mka`) opens with its sound tracks
  and no pictures. VP8 supports undisplayed key and prediction pictures. VP8 seeks rebuild prediction
  from the preceding key picture, including the undisplayed references on the way. VP9 is read the
  same way here and from the classic sample tables of ISO-BMFF: 4:2:0, 4:2:2, 4:4:0, and 4:4:4
  pictures of 8, 10, or 12 bits, RGB included. A picture whose coded size differs from the size its
  track declares is returned at its own. Deeper samples are rounded to eight bits, and 4:4:0 chroma
  is interpolated to 4:4:4. Packets and superframes may hold undisplayed pictures or show a stored
  picture again; only displayed pictures are counted. A picture that names no color matrix takes the
  one its container declares. AV1 follows the same rules in Matroska, WebM, and ISO-BMFF, for
  monochrome, 4:2:0, 4:2:2, and 4:4:4 pictures of 8, 10, or 12 bits in all three profiles, with film
  grain. A scalable AV1 stream shows the highest layer of its first operating point. The reader
  exposes every AAC-LC, AC-3,
  independent E-AC-3, DTS Core, FLAC, MPEG Layer II and III, Vorbis, and Opus audio track with up to eight
  channels that its decoder supports. A picture
  track remuxed from a legacy file is read as well: such a track names its codec through a Video
  for Windows header, states its setup headers inside the stream rather than in the container, and
  may store a bidirectional plane behind the plane it refers forward to. Display order is then
  taken from the clock the stream states, not from the order the container hands samples over.
  RealVideo 4 is decoded in Swag, including intra, predicted, and bidirectional pictures,
  multiple slices, and its loop filter. Its wrapping picture clock also repairs legacy
  container timestamps that put bidirectional pictures after their future reference.
  Frames stored without the bytes they all begin with, which is what mkvmerge does by default to
  several codecs, are handed to the decoder whole; a track compressed or encrypted any other way is
  not offered. A file whose tail never made it to disk is read as far as it goes. Matroska
  `CodecDelay` is removed from the audible timeline.
  Opening reads only seek, track, and cue metadata. Decoding advances one foreground demux cursor
  through complete cluster windows as playback reaches them; random access restarts it at the
  preceding video cue and reconstructs the coded prediction through the requested picture. No
  full-file scan competes with playback. Sound tracks become available when that progressive
  cursor reaches their playback window; `S_TEXT/UTF8`, `S_TEXT/ASS`, and `S_TEXT/SSA` subtitle
  tracks are exposed on that same media timeline, and so are the pictures of `S_HDMV/PGS`,
  `S_VOBSUB`, and `S_DVBSUB` tracks. Subtitles compressed with zlib are restored. The complete
  indexes continue in the background, and work may be interrupted through
  [[Video.Reader.requestCancel]]. Media payloads stay in the file.

- MPEG program streams (`.mpg`, `.mpeg`, `.vob`, and `.m2p`) read the first MPEG-1 or MPEG-2 video
  stream and expose its DVD linear PCM, AC-3, DTS Core, MPEG Layer II and III, and ADTS AAC-LC sound tracks. Bare video
  streams (`.m2v`, `.m1v`, and `.mpv`) read the same way, and both forms are recognized from their
  content. Reading the file once builds a compact index, in the background when the file is longer
  than 32 MiB; the media stays in the file. Pictures keep the times the program states, and otherwise follow from the frame rate and the
  repeated fields, so film stored in a broadcast rate plays at its own. Programs joined end to end
  continue on one timeline. MPEG Layer I and II sound and the linear PCM of DVD video have no
  decoder and are left out of the track list. Closed captions are exposed as text, and the
  subpictures of a DVD as pictures. Their palette lies in another file of the disc, so they show in
  white, gray and black.

- MPEG-1 and MPEG-2 video decodes 8-bit 4:2:0 and 4:2:2 pictures, progressive or interlaced, coded
  as frames or as pairs of fields. Both fields of an interlaced picture share one frame, on
  alternate lines. A picture that is damaged, incomplete, or whose reference is missing fails
  instead of being concealed. When the dimensions change along the stream, each picture has its own.

- Apple ProRes video decodes every 422 and 4444 profile, progressive or interlaced. Both fields of
  an interlaced picture share one frame, on alternate lines. Every picture is a seek point. Planes
  of 8 bits are in 4:2:2 or 4:4:4, and deep ones keep 10 or 12. A 4444 picture that carries alpha gives an RGBA image
  with straight alpha, and planes with their alpha, which deep ones keep in 8 or 16 bits. ProRes RAW is refused, and so are a damaged or
  incomplete picture and a change of the picture dimensions.
- Avid DNxHD and DNxHR (VC-3) video decodes every compression identifier of SMPTE ST 2019-1, progressive or
  interlaced, in 4:2:0, 4:2:2, 4:4:4, and RGB of 8, 10, or 12 bits. Every picture is a seek point. Alpha is left out.
- VC-1 (SMPTE ST 421) video decodes the simple, main, and advanced profiles, and so Windows Media Video 9, in
  progressive pictures, interlaced frames, and pairs of fields. Matroska, MP4, AVI, ASF, MXF, and transport stream readers
  give its pictures. A picture coded at half the size of its sequence is enlarged to it.

- MPEG transport streams (`.ts`, `.m2ts`, `.mts`, and `.m2t`) read one program with H.264, H.265,
  VC-1, MPEG-1, or MPEG-2 pictures and expose its ADTS and LATM AAC-LC, AC-3, E-AC-3, DTS Core, and MPEG Layer II and III sound tracks.
  The AC-3 frames that a disc stores inside a TrueHD track play too. DVB subtitles, one track for each service, and Blu-ray PGS subtitles are exposed as pictures. The
  CEA-608 and CEA-708 captions stored in the pictures, and the subtitle pages of teletext, are exposed as text.
  Packets of 188, 192, and 204 bytes are recognized from their content.
  [[Video.Reader.programCount]] and [[Video.Reader.program]] list the programs, and
  [[Video.Reader.open]] takes the number of the one to read. Reading the file once
  builds a compact index of pictures and sound packets, and a file longer than 32 MiB opens from its
  beginning while a background thread indexes the rest. [[Video.Reader.decodeFrameNear]] shows a
  picture past the part indexed so far without waiting for what precedes it. Random access
  starts at IDR, BLA, and CRA pictures and at H.264 recovery points. The 33-bit clock may wrap,
  and a stream that restarts its clock, such as joined recordings, continues on one timeline, also when
  its program number, its packet identifiers or the codec of its pictures change.
  Pictures damaged by lost packets are left out up to the next random access picture, and lost
  sound becomes silence, so what remains keeps its time. A program that is scrambled or changes
  its sequence parameters fails to open.

- Raw Motion JPEG (`.mjpeg` and `.mjpg`) reads consecutive, self-contained JPEG pictures of
  constant dimensions. Each picture is a seek point. The reader indexes the picture boundaries
  at open and assumes 25 frames per second because the stream carries no timestamps.

- H.264 Annex B (`.h264` and `.264`) indexes frames, field pairs and lone fields in a file or memory
  stream. Opening scans start codes and slice headers. Seek and planar decode use the
  AVC picture order and preceding IDR. The stream begins at an IDR.
  Memory management control operation 5 (MMCO 5) can restart picture order in any of the three POC types.
  IDR pictures remain the seek points.
  Parameter sets may change anywhere a valid stream lets them, and a direct seek finds the ones in
  force there. A sequence may change the size and chroma format of its pictures: each picture has
  its own dimensions, while the reader states the ones the stream starts with.
  The index holds up to 1,048,576 pictures with access units of at most 64 MiB. The nominal VUI rate, or
  25 frames per second when that timing is absent, gives the display timeline.

- H.265 Annex B (`.hevc` and `.h265`) reads H.265 streams in a file or
  memory. The two fields of a frame are shown together. It indexes up to 1,048,576 pictures at open, with access units
  up to 64 MiB. The stream begins with an IDR, BLA or CRA. Parameter sets may be sent again and
  may change anywhere the standard permits, picture dimensions and depth included, and seeking
  directly to a picture decodes it with the sets in force there.
  An end-of-sequence marker permits a new IDR, BLA or CRA. A CRA after that marker starts
  a fresh picture order range and omits the pictures of the preceding sequence still waiting
  for display. A BLA after that marker omits pending pictures when it signals
  `no_output_of_prior_pics_flag`. The reader keeps permitted RADL pictures and the RASL
  pictures of an internal CRA within one sequence. It omits RASL pictures associated with
  a BLA, an initial CRA or
  a CRA after an end-of-sequence marker. Seeking to a CRA, BLA or later picture can start
  at that access point. Seeking to a preceding leading picture reuses an earlier access
  point when available. Pictures that a later access point suppresses have no display rank.
  Units of enhancement layers are skipped, which shows the base view of a multiview stream.
  A picture with an explicit no-output flag remains available as a reference and has no display rank.
  The nominal SPS VUI rate, or 25 frames per second when timing is absent, gives the
  display timeline.

H.265 readers for MP4, Matroska, transport streams, and Annex B support progressive YCbCr pictures
with 4:2:0, 4:2:2, or 4:4:4 sampling, and monochrome pictures, at 8, 9, 10, or 12 bits, which can
differ between luma and chroma. This covers the Main, Main 10 and format range extension
profiles up to 12 bits, with PCM and lossless units, transform skip at every size, residual DPCM,
cross-component prediction, chroma quantizer offsets and high-precision weighting. The two fields of
a frame are shown together. Extended precision, separate color planes, and
the screen content and scalable extensions are not decoded.
[[Video.PlanarFrame]] retains full-height chroma at half width for 4:2:2 and full width
for 4:4:4. It rounds samples wider than eight bits to eight bits.
The planar output of a monochrome picture retains the decoded luma and supplies neutral 4:2:0
chroma planes.

[[Video.Reader.decodeFrameDeepInto]] gives the same pictures as [[Video.DeepFrame]], whose samples of sixteen bits
hold what H.264, H.265, VP9, AV1, ProRes and DNxHD decode without rounding, with the alpha of ProRes 4444. Both
frames carry a [[Video.FrameColor]]: the range, primaries, transfer, matrix, chroma location, mastering display and
content light level that the picture declares or, where it declares none, those of its MP4 or Matroska container.
Their [[Video.FieldOrder]] says whether the rows of a picture were captured at once or as two fields, and which one
came first.
The eight-bit frames and images of a PQ or HLG picture of these codecs hold sRGB colors: their light is computed
as for stills, with [[Pixel.HdrDiffuseWhite]] as the white of sRGB, and brighter light is clipped without tone
mapping. [[Video.DeepFrame.convertToLinear]] keeps that light. A player that draws such pictures reads a
[[Video.DeepFrame]] and gives [[Video.DeepFrame.hdrView]] to the renderer of Pixel, which computes the same colors on
the graphics processor. Pictures without a matrix use BT.601 or BT.709 after
their size, and PQ or HLG pictures without primaries or matrix use BT.2020.

[[Video.Heif.registerImageDecoder]] adds HEIF pictures (`.heic`, `.heif`, `.hif`, `.hej2k`, `.heics`, `.heifs`)
to the Pixel image registry. The decoder reads supported 8-, 9-, 10-, and 12-bit YCbCr HEVC
with 4:2:0, 4:2:2, and 4:4:4 sampling, and monochrome HEVC up to 12 bits. It handles single
pictures, tiled grids, overlays, and identity-derived images. AV1 items are read the same way.
It rounds higher-depth HEVC samples to eight bits before RGB output and supports direct GBR
declared by the identity color matrix. Pictures with a PQ or HLG transfer function return linear
sRGB light in RGBF16, RGBAF16 or GrayF16 instead, where one is [[Pixel.HdrDiffuseWhite]], and are not tone mapped. Overlays preserve canvas transparency and layer order.
The decoder handles clipped layers, signed 16- and 32-bit offsets, and nested overlays.
It reads RGB8 and RGBA8 uncompressed items in the compact RGB, RGBA, and ABGR
profiles and in explicit pixel-, component-, row-, or tile-component-interleaved layouts.
The explicit layouts also preserve unsigned Gray8, Gray16, RGB16, and RGBA16 samples.
Monochrome items with an embedded opacity channel preserve both channels in RGBA8 or RGBA16.
The same explicit layouts support 8- and 16-bit YCbCr 4:4:4. The compact `v308` profile
stores 8-bit 4:4:4. The explicit layouts support 8- and 16-bit YCbCr 4:4:4 with straight alpha.
The compact `v408` profile stores 8-bit YCbCr and alpha.
One tile can use 8-bit 4:2:0 or 4:2:2 with planar or interleaved chroma, including the compact
`i420`, `yv20`, `yu22`, `yv22`, `nv12`, and `nv21` profiles. Packed 8-bit 4:2:2 also supports
`2vuy`, `yuv2`, `yvyu`, and `vyuy`. Explicit 16-bit 4:2:0 and 4:2:2 items with planar or
interleaved chroma preserve precision in RGB16 for even subsampled dimensions. Packed `y210`,
`v210`, and `v410` ten-bit items also decode to RGB16.
Deflate and zlib can wrap the complete item, individual contiguous tiles, or rows of a single image tile.
It reads JPEG still items, including those whose header is stored separately.
JPEG 2000 Part 1 items preserve 8- and 16-bit grayscale, RGB, or straight RGBA.
They support full-range BT.601 YCbCr and the component roles in the item configuration.
[[Video.Heif.loadReducedPreview]] reads a smaller native JPEG 2000 level of a whole primary picture
and preserves its rotations and mirrors.
The reader applies clean apertures, rotation, and mirroring. Fractional apertures select whole pixels. A matching auxiliary image
can use HEVC, AV1, a grid of their tiles, or an uncompressed grayscale item. Color and opacity
retain their highest 8- or 16-bit precision in RGBA, including straight and premultiplied alpha.
Grid tiles can be
cropped, rotated and mirrored, and can use any coded still format. Associated ICC profiles and EXIF are
preserved as image metadata, with EXIF Orientation set to 1. [[Video.Heif.loadThumbnail]] reads a stored HEVC, JPEG, JPEG 2000, or uncompressed thumbnail
without decoding the primary picture.
If an HEIF file contains a picture track without a primary item, the image reader displays its first
HEVC picture. [[Video.Reader]] opens `.heics` and `.heifs` and reads the HEVC track in display order.
Samples marked as reference-only remain available for decoding. The picture-track reader applies
normal-rate edit-list segments, including repeated segments and empty intervals.
[[Video.Heif.registerImageEncoder]] enables saving one still in a `.heif` container. It writes opaque JPEG by default. Use
[[Pixel.Jpg.EncodeOptions]] for JPEG quality, subsampling, and progressive coding, or
[[Video.Heif.UncompressedEncodeOptions]] to store packed Gray8, Gray16, RGB8, RGBA8, RGB16, or RGBA16 samples. Raw item data can be wrapped in one Deflate or zlib stream using the same options.
[[Video.Heif.encodeUncompressedYuv]] writes planar 8-bit YCbCr 4:2:0, 4:2:2, and
4:4:4, preserving the planes, range, and color matrix. The planes can be stored
raw or as one Deflate or zlib stream.

[[Video.Avif.registerImageEncoder]] enables native AVIF output for untagged Gray8,
Gray16 and RGB8 still pictures with up to 4096 pixels per side and 8,912,896 pixels
in total. Gray8 uses 8-bit AV1 Main monochrome. Gray16 defaults to 10-bit Main;
[[Video.Avif.EncodeOptions.grayBitDepth]] can select 12-bit Professional monochrome.
RGB8 uses AV1 High 4:4:4 with an identity matrix and full-range SDR sRGB samples.
Blocks with up to eight distinct coded values are preserved exactly. Other blocks
are quantized to local palettes. In RGB8, the optional compact mode in
[[Video.Avif.EncodeOptions]] reduces palette sizes using a shared quality budget.

[[Video.Avif.registerImageDecoder]] reads AVIF stills of the three AV1 profiles: RGB and YUV
4:2:0, 4:2:2 and 4:4:4 of 8, 10 or 12 bits return RGB8, and monochrome samples return Gray8, or
Gray16 above eight bits. Grids, overlays, alpha items, clean apertures, rotations and mirrors follow
the same rules as in HEIF, and so do PQ and HLG pictures. [[Pixel.ImageReader]] plays the image
sequences of `.avif` and `.avifs` files, with their opacity, durations and loops.

H.264 readers support monochrome, 4:2:0, 4:2:2, and 4:4:4 pictures of 8, 9, and 10 bits, including
CAVLC and CABAC and the High 10, High 4:2:2, and High 4:4:4 Predictive profiles. Planar output
rounds deeper samples to eight bits, and luma and chroma must share one depth. High 4:4:4 Predictive
supports transform bypass at luma QP zero for monochrome and jointly coded colour.
Separately coded colour planes are supported in 8-bit streams, with any number of slices in each
plane. Baseline streams may split their pictures into slice groups, order their slices freely and
repeat them, and Extended ones may also partition the data of CAVLC slices and use SP slices, but not
SI ones. A picture that lost the residual partition of a slice decodes without that residual, unless
that partition held raw samples. Scalable and multiview streams give the
pictures of their base layer or view.
Planar output preserves the decoded chroma layout. Monochrome output provides neutral 4:2:0
chroma planes and retains the source luma range.

Interlaced H.264 streams give whole frames that interleave the lines of their two fields, without
deinterlacing. Field pairs and macroblock-adaptive frames are both supported. MP4 and Matroska may
store the two fields of a frame in one sample or in two consecutive ones: either way they are one
frame, at the time of its first field. A frame with one field shows each row of it twice, except in
MPEG transport streams, which leave it out as damaged by a lost packet.

Frame numbers that a stream declares it may skip count as reference frames, as the standard asks.
A High 4:4:4 Predictive stream of an encoder that is known to depart from the standard, such as x264
before build 151, decodes the way that encoder meant it.

MPEG-4 Part 2 does not fix its inverse transform to the last level. Every stream decodes with the
same one, those of Xvid included, whose own differs: after 300 pictures predicted one from another,
samples were at most 11 levels apart, and the pictures 49 dB or closer.

[[Video.Subtitle.Track.loadOwned]] decodes SubRip (`.srt`), WebVTT (`.vtt`), ASS/SSA (`.ass` and
`.ssa`), LRC (`.lrc`), and MicroDVD (`.sub`) documents. UTF-8, UTF-16, UTF-32, and Windows-1252
text are detected. The decoder keeps cue timing and readable text while leaving font, color,
position, outline, and synchronization choices to the player.

[[Video.Reader.pictureSubtitleTrack]] gives the subtitles a container stores as pictures: PGS of
Blu-ray discs, VobSub of DVD video, and DVB. The track lists its cues at once and
[[Video.Subtitle.PictureTrack.decode]] makes the RGBA images of one, placed on a canvas that covers
the video picture. A display change within a VobSub unit, and DVB objects made of character codes,
are not decoded.

Decoding and encoding are separate implementations of a format, under `src/decode`
and `src/encode`, laid out as the Pixel image codecs are. A format that has
something to choose takes an options structure the same way they do, such as
[[Avi.EncodeOptions]] and [[Mp4.EncodeOptions]].

Unsupported picture or sound codecs fail or remain unavailable rather than being mistaken for
decoded media.
Alpha is discarded during encoding, and decoded frames use
[[Pixel.PixelFormat.RGB8]]. Malformed streams, unsupported codecs, inconsistent
frames, and file access errors use Swag's normal `fail` mechanism.
*/

#global #[Swag.StrictSafety]

#import("core")
#import("audio")
#import("pixel")

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Video"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/std/modules/video"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.video"
    cfg.genDoc.titleContent = "Video"
    cfg.genDoc.titleToc     = "Video documentation"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
