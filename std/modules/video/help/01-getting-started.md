# Reading and writing video

A video is read as a stream and written as a stream. [[Video.Reader]] opens a file by reading its
metadata and decodes one frame at a time; [[Video.Writer]] encodes one frame at a time into its
destination. Encoded media stays in the source. Readers retain container indexes, codec reference
pictures, and bounded decoding and audio buffers; they do not retain every decoded frame.
[[Video.Clip]] holds the frames a program builds in memory before encoding them.

## Playing a stream

```swag
var reader = try Video.Reader.open("clip.y4m")
var frame: Pixel.Image
for index in reader.frameCount()
{
    try reader.decodeFrameInto(ref frame, index)
}
```

[[Video.Reader.decodeFrameInto]] reuses the caller's output image when its geometry and format
match. Codec references and parallel decoding keep additional bounded buffers. Reading frames
in order avoids restarting prediction from a sync point; random access has the cost of the
selected codec and container. [[Video.Reader.frameCount]] returns
zero when the format cannot report a count without decoding the stream, and a stream read
that way ends by failing rather than by returning a frame.

A frame whose picture is damaged fails to decode, and so do those that follow it up to the next
one that decodes on its own: no picture is concealed. The same reader goes on from there, and sound
and subtitles are not concerned. [[Video.Reader.missingFramesAt]] tells which frames are missing
around the one that failed. An empty range means that the failure is not about a picture.

```swag
var index = 0_u64
while index < reader.frameCount()
{
    var problem: Swag.Error
    catch reader.decodeFrameInto(ref frame, index) into problem
    let missing = reader.missingFramesAt(index)
    if missing.isEmpty()
    {
        try problem.raise()
    }

    index = Math.max(missing.end, index + 1)
}
```

A long transport stream has no index of its own: the reader opens its beginning and indexes the
rest in the background. [[Video.Reader.decodeFrameInto]] waits for the frames before the one it
returns, which can mean reading gigabytes. [[Video.Reader.decodeFrameNear]] takes a time instead and
reads a few megabytes around it. The rank it returns is provisional until the index gets there:

```swag
var position = try reader.decodeFrameNear(ref frame, seconds)

// Later, for example each time a frame is drawn.
if position.isProvisional
{
    position = try reader.resolvePosition(position)
}
```

The file stays open until the reader is closed, so it must remain available and unchanged.
[[Video.Reader.openMemory]] reads an encoded stream already held in memory, borrowing it
rather than copying it.

## Producing a video

Create an empty clip with fixed geometry and a [[Video.FrameRate]], add matching images,
then call [[Video.Clip.save]]. Use [[Video.Writer]] directly when the frames are produced
one at a time and never all exist together, which is what a recorder or a renderer does.

The encoders accept every 8-bit Pixel RGB or BGR format and drop alpha. A decoded round trip
differs from what was written by a few channel values, and by more than that on a format that
compresses.

## Choosing a format

The extension of the file selects the codec, so choosing one is choosing a name.

| Extension | Reads | Writes | Costs |
| --- | --- | --- | --- |
| `.y4m` | 8-bit monochrome, 4:1:1, 4:2:0, 4:2:2 and 4:4:4 planar YCbCr | 4:1:1, 4:2:0, 4:2:2 and 4:4:4 planar YCbCr | Frames are uncompressed; storage scales with resolution, plane layout, and frame rate. RGB-to-YCbCr conversion can change channel values. |
| `.avi` | Motion JPEG, MPEG-4 Part 2, and uncompressed RGB555 16-bit, RGB 24-bit, or RGB 32-bit frames; integer PCM audio | Motion JPEG | BI_RGB 16-bit frames use the default RGB555 layout. The writer stores independent JPEG frames. Motion JPEG seeks directly; MPEG-4 Part 2 reconstructs prediction dependencies from a sync picture. |
| `.mp4`, `.m4v`, `.mov` | Motion JPEG, MPEG-1, MPEG-2, H.264 or H.265 in ISO-BMFF sample tables; AAC-LC, AC-3, or Layer II or III audio; `tx3g`, `wvtt` and `stpp` text | Motion JPEG | Motion JPEG seeks directly. A coded stream seeks to a sync sample and decodes forward while returning pictures in presentation order. |
| `.mkv` | H.264, H.265, MPEG-1, MPEG-2, or MPEG-4 Part 2 in Matroska EBML blocks, including Xiph, fixed, and EBML video lacing; multiple AAC-LC, AC-3, E-AC-3, DTS Core, FLAC, Layer II or III, Vorbis, or Opus audio tracks | — | Opening reads seek, track, and cue metadata. Playback indexes cluster windows as needed; coded seeks restart at a suitable cue and reconstruct prediction dependencies. |
| `.mpg`, `.mpeg`, `.vob`, `.m2v` | MPEG-1 or MPEG-2 pictures in a program stream or bare video stream; DVD linear PCM, AC-3, DTS Core, Layer II or III, or AAC-LC audio | — | Opening reads the whole file once to index it. A seek decodes forward from the preceding intra picture. |
| `.mjpeg`, `.mjpg` | Consecutive JPEG pictures of constant dimensions, with an assumed rate of 25 frames per second | — | Opening indexes picture boundaries. Each picture is a seek point. |

YUV4MPEG2 computes frame offsets when its markers have a constant size; otherwise it walks the
stream. Its `Awidth:height` tag sets sample aspect ratio for `Reader.displayWidth` and
`Reader.displayHeight`; `A0:0` leaves stored geometry unchanged. AVI reads offsets from the
container index, and ISO-BMFF expands its chunk and sample tables once when the stream opens.
H.264 and H.265 in ISO-BMFF or Matroska seek to the nearest preceding sync picture and decode
prediction dependencies forward, so a distant random seek costs the group of pictures it enters
rather than one frame.
Laced Matroska video pictures use `DefaultDuration`, or share a declared `BlockDuration`; the
reader rejects a multi-picture block when neither supplies a reliable timestamp step.

## Reading sound tracks

File-backed AVI, ISO-BMFF, Matroska, and MPEG program stream readers expose playable sound tracks through
[[Video.Reader.audioTrackCount]] and [[Video.Reader.audioTrack]]. Each [[Audio.SoundFile]] owns a
compact packet table and reopens the container through its own cursor, so sound and picture stream
in parallel without sharing a seek position or retaining compressed payloads. Matroska preserves
every supported track and puts the container's default track at index zero.

Memory-backed readers expose pictures but no sound track because a voice needs an independently
owned streaming cursor. AVI exposes integer PCM tracks; ISO-BMFF exposes AAC-LC mono/stereo, AC-3,
and MPEG Layer II and III tracks. Matroska exposes AAC-LC, AC-3, the supported independent E-AC-3 profile, DTS Core,
FLAC, MPEG Layers II and III, Vorbis, and Opus
tracks within the channel counts their decoders support, preserves their speaker order, and
subtracts `CodecDelay` priming from playback and seeking. Unsupported
sound codecs remain unavailable while a supported picture track stays playable.

## Controlling how a stream is encoded

A format that has something to configure takes an options structure, exactly as the Pixel image
encoders do. Pass it to [[Video.Clip.save]], [[Video.Clip.encode]] or [[Video.Writer.create]];
passing nothing takes the defaults of the selected format.

```swag
try clip.save("capture.avi", Video.Avi.EncodeOptions{quality: 80, chroma: .Yuv420})
```

[[Avi.EncodeOptions]] and [[Mp4.EncodeOptions]] select JPEG quality and chroma sampling for each
Motion JPEG frame. Both default to 4:4:4 and can write 4:2:2 or 4:2:0.
Odd dimensions retain their original size and repeat the edge samples for chroma averaging.
MP4 options can also set `pixelAspectWidth` and `pixelAspectHeight` to write a `pasp` pixel
aspect ratio; leave both zero to omit it. It preserves coded frame dimensions while readers report
the corresponding display geometry. [[Y4m.EncodeOptions]] selects 4:1:1, 4:2:0, 4:2:2, or 4:4:4
planar chroma output; the default is 4:4:4. Subsampled output averages chroma over its sampling
group. 4:1:1 needs width divisible by four; 4:2:0 and 4:2:2 need even width, and 4:2:0 also needs
even height.

The fragmented software H.264 recorder accepts [[Mp4.SoftwareVideoRateControl]] to steer its
per-picture QP toward an average video rate. The reservoir smooths packet-size changes but does
not guarantee a per-frame bitrate or final file size; query
`SoftwareRecording.videoQuantizationQp` to inspect the base QP selected for the latest video slot,
and `SoftwareRecording.videoPacketByteCount` for the cumulative H.264 packet payload bytes accepted.
`SoftwareRecording.videoEncodeLatency` and `SoftwareRecording.peakVideoEncodeLatency` tell whether
encoding keeps up with the slots, and `SoftwareRecording.droppedFrameCount` how many slots the
capture missed.

## Reading subtitle tracks

ISO-BMFF and Matroska readers expose text tracks through [[Video.Reader.subtitleTrackCount]] and
[[Video.Reader.subtitleTrack]], from files and memory, with the container's default track at index
zero. Cue times are on the timeline of [[Video.Reader.frameTimestamp]]:
[[Video.Subtitle.Track.presentationAt]] returns the text to draw over a picture. An ISO-BMFF
reader reads its text at open. A file-backed Matroska reader publishes its tracks from the
background, so their count can grow after the open. The closed captions that H.264, H.265 and MPEG-2 pictures
carry, CEA-608 and CEA-708, are text tracks too in these files and in bare video, program and transport
streams, and so are the `c608` tracks of QuickTime files. Transport streams also expose the subtitle pages of
teletext. The tracks of streams come once the whole file is indexed. A reader opened with `pictureOnly` exposes no
subtitle track and does not read any.

## Reading chapters, track descriptions and attachments

The same readers describe what their container holds. [[Video.Reader.track]] lists every declared
track with its identity, language, title and default and forced flags, whether this module can play
it or not. [[Video.Reader.audioTrackInfo]] and [[Video.Reader.subtitleTrackInfo]] lead from a
playable track to its description.

[[Video.Reader.chapter]] lists chapters in container order, each one followed by the chapters
nested in it. A file can hold several lists, told apart by [[Video.ChapterInfo.edition]]. A list marked
by [[Video.ChapterInfo.isOrdered]] states an order of play: its chapters can repeat, skip or reorder
parts of the file. When it is the default list, the reader presents the result as one continuous
timeline, on which frames, sound, subtitles and chapters are placed. Pass `storedOrder: true` to
[[Video.Reader.open]] to read the file as it is stored. A chapter with
[[Video.ChapterInfo.isElsewhere]] plays another file, which the reader does not open.

[[Video.Reader.attachment]] gives the name, type and size of a file attached to a Matroska
container. [[Video.Reader.readAttachment]] then reads as much of it as the caller's buffer holds,
so a file never decides how much memory it takes. Names are untrusted text: do not use one as a
path.

## Adding a format

A format is a codec registered against [[Video.IDecoder]] and [[Video.IEncoder]] and selected
by filename extension, exactly like the image codecs of the Pixel module — and laid out the same
way, one subfolder per format on each side, even when that subfolder contains one source file:

```
src/decode/reader.swg    the registry, and Video.Reader
src/decode/y4m/y4m.swg   Y4m.Decoder, and the layout of the format
src/decode/avi/avi.swg   Avi.Decoder, and the layout of the container
src/decode/mp4/mp4.swg   Mp4.Decoder, and the ISO-BMFF sample tables
src/decode/matroska/     Matroska.Decoder, EBML, tracks, blocks, and lacing
src/decode/mpegps/       MpegPs.Decoder, packets, and elementary stream layouts
src/decode/mpeg2/        MPEG-1 and MPEG-2 pictures, whatever container holds them
src/encode/writer.swg    the registry, and Video.Writer
src/encode/y4m/y4m.swg   Y4m.Encoder
src/encode/avi/avi.swg   Avi.Encoder
src/encode/mp4/mp4.swg   Mp4.Encoder
```

Decoding and encoding one format are two independent implementations that share only its binary
layout, and that layout is declared on the decoding side, where reading it comes first.

A codec reads through [[Core.ByteSource]] and writes through [[Core.ByteSink]], which are what keep it
independent of files and memory alike, and it implements random access itself: a fixed frame size
computes an offset, an indexed container reads the index, and a format with inter-coded frames
seeks to a keyframe and decodes forward.

A container whose header carries a total it only learns at the end — the size of the file, the
number of frames, the offset of an index — reserves that field when it writes the header and
rewrites it with [[Core.ByteSink.patch]] once the last frame lands. That is what keeps a writer at
the memory cost of one frame instead of the cost of the result, and it is how the AVI encoder
works.

## What a codec is tested against

Decoder conformance uses independent files from `tests/fixtures/`, alongside focused malformed-input
and encoder/decoder roundtrip tests. The external corpus includes a camera recording, standard
research sequences, synthetic clips encoded by FFmpeg, and edited container layouts that no single
writer produces. `tests/README.md` records their sources, coverage, and redistribution terms.
Roundtrip tests complement that corpus; they cannot establish interoperability on their own.
