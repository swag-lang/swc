//! Format: Format-neutral video decoder registry and reader.
//! Supported: Decoder selection by content or extension, streamed frame decoding, metadata, seeking, and optional audio and subtitle tracks.
//! Not supported: This file does not parse a concrete video or container format.
//! Role: This file owns decoder registration and the public reader that delegates to concrete format subfolders.
//
#global public

using Core, Core.Errors, Pixel, Audio

// One registered decoder: the format it reads, and the type that reads it.
internal struct DecoderDesc
{
    format: StreamFormat
    type:   *const Swag.TypeInfoStruct
}

#[Swag.Compiler]
private func builtinDecoderFormat!{T}()->StreamFormat
{
    var codec: T
    return codec.IDecoder.format()
}

#[Swag.Macro]
private func builtinDecoder!{T}()->DecoderDesc =>
{#run builtinDecoderFormat!{T}(), #typeof(T)}

private const BuiltinDecoders = [
    builtinDecoder!{Y4m.Decoder}(),
    builtinDecoder!{Avi.Decoder}(),
    builtinDecoder!{Mp4.Decoder}(),
    builtinDecoder!{Matroska.Decoder}(),
    builtinDecoder!{Flv.Decoder}(),
    builtinDecoder!{Asf.Decoder}(),
    builtinDecoder!{Mxf.Decoder}(),
    builtinDecoder!{Ivf.Decoder}(),
    builtinDecoder!{Av1.ElementaryReader}(),
    builtinDecoder!{Mjpeg.Decoder}(),
    builtinDecoder!{H264.AnnexBReader}(),
    builtinDecoder!{Hevc.AnnexBReader}(),
    builtinDecoder!{Mpeg4.ElementaryReader}(),
    builtinDecoder!{MpegPs.Decoder}(),
    builtinDecoder!{MpegTs.Decoder}()]

// Decodes one video format, one frame at a time, from a byte source.
//
// A decoder instance is created per [[Video.Reader]] and keeps whatever state its format
// needs between frames. It never holds the stream: everything it reads comes from the
// [[Core.ByteSource]] it is handed, so a decoder written this way costs the same memory on a
// ten-frame stream and on a ten-hour one.
//
// The two positioning operations are separate on purpose. `seekFrame` is where a format
// implements random access — a trivial multiplication for a fixed frame size, an index lookup
// for a container that carries one, a keyframe followed by decoding forward for an inter-coded
// format — while `decodeFrame` only ever decodes the frame the decoder is already positioned on.
interface IDecoder
{
    // Describes the format this decoder reads.
    //
    // The registry stores the result once, at registration, and derives extension matching
    // from it. It is called on a decoder with no instance behind it, so it must return a
    // constant and must not read the decoder's own state.
    mtd format()->StreamFormat

    // Reads the stream header, positions `source` on the first frame, and describes the stream.
    //
    // Fails when the stream is not in this decoder's format, is malformed, or uses features
    // the decoder does not support.
    mtd open(source: *ByteSource)->StreamInfo fail
        where ends me
        where me apart from source
        where ends source.window
        where source.window apart from me
        where waits

    // Positions the decoder so the next decoded frame is `index`.
    //
    // Repositioning to the frame the decoder is already on does nothing, which is what makes
    // ordered playback free of seeks.
    mtd seekFrame(source: *ByteSource, index: u64) fail
        where ends me
        where me apart from source
        where ends source.window
        where source.window apart from me
        where waits

    // Decodes the frame the decoder is positioned on into `target`, then advances to the next.
    //
    // `target` is reused when it already has the stream geometry and pixel format, and is
    // recreated otherwise, so a caller decoding a whole stream allocates one frame in total.
    mtd decodeFrame(source: *ByteSource, target: *Image) fail
        where lends target
        where ends me
        where me apart from source, target
        where ends source.window
        where source.window apart from me, target
        where ends target
        where target apart from me, source
        where waits

    // Returns the first frame at or after `index` that decodes without any earlier frame.
    //
    // In an intra-only format that is `index` itself; in an inter-coded one it is the next
    // sync sample, or the picture that completes a gradual refresh. Returns the frame count when no such frame remains, so a caller that must
    // drop work — a player hopelessly behind its clock — can jump to the result and pay for
    // one decoded frame instead of every frame in between.
    mtd syncFrameAt(index: u64)->u64
        where ends me
}

// Optional discovery for a decoder whose stream can be identified from a bounded prefix.
//
// The registry calls this interface without an instance. A probe reads no decoder state,
// never opens a file, and returns false when the supplied prefix is inconclusive.
interface IVideoSignatureProbe
{
    // Reports whether `bytes` identifies a stream belonging to this decoder.
    mtd matchesSignature(bytes: [..] const u8)->bool
}

// Optional discovery of a container whose streams lie past the bounded prefix.
//
// Opening a file consults it when no signature is conclusive: the decoder then reads the file
// itself and says what it cannot play. A decoder without it answers with its signature.
interface IVideoContainerProbe
{
    // Reports whether `bytes` begins a container of this decoder, whatever it holds.
    mtd matchesContainer(bytes: [..] const u8)->bool
}

// Internal capability for a container whose sample index is built on first decode.
internal interface IDeferredDecoder
{
    mtd frameCount()->u64
    mtd frameRate()->FrameRate
    mtd durationInSeconds()->f64

    // Whether another thread still indexes the stream.
    mtd isIndexing()->bool

    // Returns once no other thread indexes the stream.
    mtd waitForIndex()
    mtd requestCancel()
}

// Internal capability for containers that can leave other tracks unindexed.
internal interface IPictureOnlyDecoder
{
    // Called before opening a reader that exposes no sound or subtitle tracks.
    mtd skipOtherTracks()
}

// Internal capability for a container that lists its tracks before a decoder is chosen.
//
// It is called without an instance, as [[Video.IVideoSignatureProbe]] is.
internal interface ITrackListDecoder
{
    // Reads the description of every declared track, from the start of `source`.
    mtd readTracks(source: *ByteSource)->Array!{TrackInfo} fail
        where ends source.window
        where source.window apart from me
}

// Describes one program of a stream that multiplexes several of them.
struct ProgramInfo
{
    public
    {
        number:          u32      // Number that selects the program in [[Video.Reader.open]].
        hasPictures:     bool     // The program declares a picture track, decodable or not.
        soundTrackCount: u32      // Sound tracks the program declares in codecs this module knows.
    }
}

// Internal capability for a container that carries several independent programs.
internal interface IProgramDecoder
{
    // Called before opening a reader for one given program.
    mtd selectProgram(number: u32)
    mtd const programCount()->u32
    mtd const program(index: u32)->ProgramInfo
    mtd const programNumber()->u32
}

// Optional decoder capability exposing sound tracks carried by a video container.
interface IAudioDecoder
{
    // Returns the number of playable sound tracks.
    mtd audioTrackCount()->u32

    // Returns a sound track owned by the decoder, or `null` past the end.
    mtd audioTrack(index: u32)->maybe *const SoundFile
}

// Optional decoder capability exposing timed text tracks carried by a video container.
interface ISubtitleDecoder
{
    // Returns the number of playable subtitle tracks.
    mtd const subtitleTrackCount()->u32

    // Returns a subtitle track owned by the decoder, or `null` past the end.
    mtd const subtitleTrack(index: u32)->maybe *const Subtitle.Track
}

// Internal capability for a container that replaces its tracks while it is indexed.
internal interface IReplacedTracksDecoder
{
    // Releases the replaced tracks, apart from those published together with `playing`.
    mtd releaseReplacedTracks(playing: maybe *const SoundFile)
}

// Internal capability for a container that carries subtitles stored as pictures.
internal interface IPictureSubtitleDecoder
{
    mtd const pictureSubtitleTrackCount()->u32
    mtd const pictureSubtitleTrack(index: u32)->maybe *const Subtitle.PictureTrack
}

// Optional decoder capability handing pictures over without converting them to RGB.
//
// A codec that reconstructs planar YCbCr implements this so a consumer drawing through a
// renderer never pays for a conversion on the processor: at 4K that conversion costs more than
// the entropy decode, the reconstruction and the loop filter together.
interface IPlanarDecoder
{
    // Returns whether the open stream decodes to planar pictures.
    //
    // A container carries more than one codec, so the capability is answered per stream and not
    // per decoder: an ISO-BMFF reader implements this and still says no for a Motion JPEG track.
    mtd hasPlanarFrames()->bool

    // Decodes the frame the decoder is positioned on into `target`, then advances to the next.
    //
    // Answers the same picture [[Video.IDecoder.decodeFrame]] would, in the codec's own layout.
    mtd decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail
        where lends target
        where ends me
        where me apart from source, target
        where ends source.window
        where source.window apart from me, target
        where ends target
        where target apart from me, source
        where waits
}

// Optional decoder capability handing planar pictures over with every bit their codec decodes.
//
// A decoder that implements it also implements [[Video.IPlanarDecoder]], whose answer tells whether the open
// stream has planar pictures. The reader widens the planes of a decoder that has only the other one.
interface IDeepDecoder
{
    // Decodes the frame the decoder is positioned on into `target`, then advances to the next.
    mtd decodeFrameDeep(source: *ByteSource, target: *DeepFrame) fail
        where ends me
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
}

// Optional decoder capability reaching a clean decode point by time without the frames around it.
//
// A seek to a frame reads everything between the container's index entry and that frame, and what
// follows it while pictures are reordered. A still that only stands for a moment — a thumbnail, a
// chapter mark — needs the clean point alone, which is a tenth of a second of a film instead of
// several seconds of it.
interface IKeyPictureDecoder
{
    // Positions the decoder on the clean decode point at or before `seconds`.
    //
    // Reads that point alone, so the next decoded picture is it. Returns false when the stream has
    // no index to find one by; the reader then seeks the way it seeks to a frame.
    mtd seekKeyPicture(source: *ByteSource, seconds: f64)->bool fail
        where ends any Flv.StreamIndex
        where ends any MpegTs.StreamIndex
        where ends any Mxf.StreamIndex
        where ends me
}

// Where the picture that [[Video.Reader.decodeFrameNear]] decoded stands in the stream.
struct FramePosition
{
    public
    {
        index:         u64      // Rank of the frame, or an estimate of it.
        seconds:       f64      // Time of the frame, or an estimate of it when the clock of the stream breaks before it.
        isProvisional: bool     // The two others can change: see [[Video.Reader.resolvePosition]].
    }

    internal
    {
        storedAt: u64     // Where the picture lies in the file.
        clock:    u64     // Time its container states, which tells it from its neighbors.
    }
}

// Internal capability for a container that reaches a time its index does not cover yet.
internal interface ITimeSeekDecoder
{
    // Positions the decoder on the picture at `seconds`, reading only what lies around it.
    //
    // Returns false when the picture has a rank already: the reader then seeks to that rank.
    mtd seekTime(source: *ByteSource, seconds: f64, position: *FramePosition)->bool fail
        where ends any Flv.StreamIndex
        where ends any MpegTs.StreamIndex
        where ends any Mxf.StreamIndex
        where ends me

    // Returns `position` with its final rank, or as it is while the index does not reach it. Fails when
    // the index will never do.
    mtd const resolvePosition(position: FramePosition)->FramePosition fail
}

// Internal capability for a container that can state another order of play than the one of its media.
internal interface IOrderedDecoder
{
    // Asks for the media as stored. It must be called before the stream opens.
    mtd keepStoredOrder()
}

// Internal capability for a container whose sync index is in decoding order.
internal interface ISyncPictureDecoder
{
    // Decodes the indexed sync sample without presenting the pictures reordered around it.
    mtd decodeSyncPicture(source: *ByteSource, rank: u64, target: *Image)->bool fail
}

// Optional decoder capability exposing exact presentation timestamps.
interface ITimedDecoder
{
    // Returns the presentation time of frame `index`, in seconds.
    mtd frameTimestamp(index: u64)->f64

    // Returns the frame presented at `seconds`, or the frame count past the end.
    mtd frameAtTime(seconds: f64)->u64
}

// A timestamp in a container clock. One tick is `1 / timescale` seconds.
struct FrameTimestamp
{
    public
    {
        ticks:     s64     // Signed timestamp in the units of this clock.
        timescale: u32     // Ticks per second, or zero when the clock is unavailable.
    }
}

// The sync status recorded by a container for one picture.
enum FrameSyncStatus
{
    Unavailable     // The reader has no source sync status for this picture.
    NonSync         // The source sync-sample table omits this sample.
    Sync            // The source sync-sample table includes this sample.
}

// Indexed timing for one presented picture, with its source clock and playback clock separate.
struct FrameDiagnostics
{
    public
    {
        playback:   FrameTimestamp      // Presentation timestamp on the reader's playback timeline.
        media:      FrameTimestamp      // Presentation timestamp on the original media track's clock.
        syncSample: FrameSyncStatus     // Authored sync status for the picture.
    }
}

impl FrameDiagnostics
{
    // Reports whether both presentation timestamps have known clocks.
    mtd const isValid()->bool => .playback.timescale != 0 and .media.timescale != 0
}

// Optional read-only diagnostics for a decoder with immutable presentation and source indexes.
internal interface IFrameDiagnostics
{
    mtd const frameDiagnostics(index: u64)->FrameDiagnostics
}

// Consecutive frames of a stream, from `first` up to `end`, which is not one of them.
struct FrameRange
{
    public
    {
        first: u64     // First frame of the range.
        end:   u64     // First frame after it.
    }
}

impl FrameRange
{
    // Reports whether the range holds no frame.
    mtd const isEmpty()->bool => .first >= .end
}

// Decodes the frames of a video stream without holding the stream in memory.
//
// A reader owns its source and its decoder instance. Frame `index` is zero-based; decoding
// frames in order never seeks, and decoding them out of order costs whatever random access
// costs in that format.
//
// A damaged frame fails to decode, and so do the ones that predict from it. The reader conceals
// neither and stays usable: [[Video.Reader.missingFramesAt]] tells which frames went with it and
// where to go on. Sound and subtitle tracks do not depend on the pictures.
//
// Each frame has the size its picture is coded at. [[Video.Reader.width]] and [[Video.Reader.height]]
// state the size declared when the stream opens, and some streams change it along the way: a call
// recorded by a browser follows the network, and a broadcast can join programs of different shapes.
// The reader scales nothing, so a consumer takes the size from the decoded frame. The shape of the
// samples stays that of the stream.
//
// The stream must remain available and unchanged while the reader is open: a file-backed
// reader keeps the file open, and a memory-backed reader borrows the bytes it was given.
#[Swag.NoCopy]
struct Reader
{
    internal
    {
        source:            ByteSource                           // Bytes of the encoded stream.
        info:              StreamInfo                           // What the decoder reported when opening.
        format:            StreamFormat                         // Format claimed by the selected decoder.
        decoder:           maybe IDecoder                       // Decoder instance owned by this reader.
        audioDecoder:      maybe IAudioDecoder                  // Optional sound-track capability.
        subtitleDecoder:   maybe ISubtitleDecoder               // Optional timed-text capability.
        pictureSubtitles:  maybe IPictureSubtitleDecoder        // Optional subtitle pictures.
        planarDecoder:     maybe IPlanarDecoder                 // Optional unconverted-picture capability.
        deepDecoder:       maybe IDeepDecoder                   // Optional capability of keeping every bit.
        timedDecoder:      maybe ITimedDecoder                  // Optional exact-timestamp capability.
        keyPictureDecoder: maybe IKeyPictureDecoder             // Optional clean-point-by-time capability.
        timeSeekDecoder:   maybe ITimeSeekDecoder               // Optional seek past the indexed part.
        deferred:          maybe IDeferredDecoder               // Optional deferred sample-index capability.
        programDecoder:    maybe IProgramDecoder                // Optional multiplexed-program capability.
        listDecoder:       maybe IContainerInfoDecoder          // Finds the chapters and attachments, some of them late.
        container:         maybe *const ContainerInfo           // What the container describes beside its media, owned by the decoder.
        decoderType:       maybe *const Swag.TypeInfoStruct     // Concrete decoder type, used to release it.
        missingFrames:     Array!{FrameRange}                   // Frames a decode found missing, sorted and apart from each other.
    }
}

impl Reader
{
    internal var decoders: SharedList!{DecoderDesc}
    private const SignatureBytes = 4096_u64

    // Registers a decoder type unless it is already present.
    //
    // `T` must implement [[Video.IDecoder]]. Registration stores its format and its type;
    // instances are created on demand, one per open reader.
    func registerDecoder!{T}()
    {
        #assert(Reflection.hasInterface(#typeof(T), IDecoder))

        registerDecoderImplementation(#typeof(T), Swag.makeInterface(null, #typeof(T), IDecoder))
    }

    // Non-generic bridge used by registerDecoder after its body is instantiated in the caller's
    // module. The registry itself remains module-internal.
    #[Swag.NoDoc]
    func registerDecoderImplementation(type: *const Swag.TypeInfoStruct, itf: IDecoder)
        where decoders keeps itf
    {
        for codec in BuiltinDecoders where codec.type == type
        {
            return
        }

        decoders.addOnce({itf.format(), type}, func|type|(decoder) => decoder.type == type)
    }

    // Returns the format read by each registered decoder, in registration order.
    //
    // The result is owned by the caller and is a snapshot: registering another decoder
    // afterwards does not change it. Use it to build the format list of an open dialog.
    func decodableFormats()->Array!{StreamFormat}
    {
        var result: #returntype
        result.reserve(BuiltinDecoders.count + decoders.count())
        for codec in BuiltinDecoders
        {
            result.add(codec.format)
        }

        for decoder in decoders
        {
            result.add(decoder.format)
        }

        return result
    }

    // Returns whether a registered decoder claims `fileName`, by its extension alone.
    func canOpen(fileName: string)->bool => findDecoder(fileName) != null

    // Reports whether `bytes` identifies exactly one registered video format. When supplied,
    // `result` receives that format on success and is unchanged on failure. The probe reads
    // at most the first 4096 bytes and does not open or validate a stream.
    func tryDetectFormat(bytes: [..] const u8, result: maybe *StreamFormat = null)->bool
    {
        if let match = findSignatureDecoder(bytes)
        {
            if result
            {
                deref result = match.format
            }

            return true
        }

        return false
    }

    private func findSignatureDecoder(bytes: [..] const u8)->maybe *const DecoderDesc => findMatch(bytes, ref matchesSignature)

    private func matchesSignature(codec: *const DecoderDesc, head: [..] const u8)->bool
    {
        let probe = Swag.makeInterface(null, codec.type, IVideoSignatureProbe)
        return probe and probe.matchesSignature(head)
    }

    private func matchesContainer(codec: *const DecoderDesc, head: [..] const u8)->bool
    {
        let probe = Swag.makeInterface(null, codec.type, IVideoContainerProbe)
        return probe ? probe.matchesContainer(head) : matchesSignature(codec, head)
    }

    // Returns the only registered decoder that recognizes the first bytes, or `null`.
    private func findMatch(bytes: [..] const u8, matches: func(*const DecoderDesc, [..] const u8)->bool)->maybe *const DecoderDesc
    {
        let head  = bytes[until Math.min(bytes.count, SignatureBytes)]
        var found: maybe *const DecoderDesc
        let count = BuiltinDecoders.count + decoders.count()
        for index in count
        {
            let codec = index < BuiltinDecoders.count ? ref BuiltinDecoders[index] : decoders.at(index - BuiltinDecoders.count)
            if not matches(codec, head)
            {
                continue
            }

            if found
            {
                return null
            }

            found = codec
        }

        return found
    }

    // Names the container that `head` starts when it is one of those left out by choice, or returns nothing.
    private func unsupportedContainer(head: [..] const u8)->string
    {
        const Containers = [
            {name: "Ogg",       signature: "OggS"},
            {name: "RealMedia", signature: ".RMF"},
            {name: "NUT",       signature: "nut/multimedia container"}]
        for container in Containers where Utf8.startsWith(head, container.signature)
        {
            return container.name
        }

        return ""
    }

    // Chooses the decoder of a file from its name and first bytes.
    //
    // The content decides when it contradicts the extension of a built-in format. An application
    // that registers a decoder for an extension keeps every file of that name.
    private func selectDecoder(fileName: string, head: [..] const u8)->maybe *const DecoderDesc
    {
        var named: maybe *const DecoderDesc
        for ref codec in BuiltinDecoders where codec.format.matches(fileName)
        {
            if matchesContainer(codec, head)
            {
                return codec
            }

            named = named orelse codec
        }

        if not named
        {
            if let registered = findDecoder(fileName)
            {
                return registered
            }
        }

        return findSignatureDecoder(head) orelse findMatch(head, ref matchesContainer) orelse named
    }

    // Returns the registered decoder claiming `fileName`, or `null` when none does.
    internal func findDecoder(fileName: string)->maybe *const DecoderDesc
    {
        for ref codec in BuiltinDecoders where codec.format.matches(fileName)
        {
            return codec
        }

        for decoder in decoders where decoder.format.matches(fileName)
        {
            return decoder
        }

        return null
    }

    // Opens `fileName` and reads its stream metadata.
    //
    // The first bytes select the decoder when they identify a container, so a renamed file or one
    // without an extension still opens. Otherwise the extension does. A fragmented MP4 scans each fragment header at open
    // and recovers completed fragments when the final one is incomplete. Frame payloads remain
    // in the file and are read only when requested. The file stays open until the reader is closed.
    // Raw Motion JPEG indexes up to 1,048,576 pictures at open and assumes 25 frames per second.
    // It needs consecutive complete JPEG pictures of constant dimensions.
    //
    // An H.264 or H.265 Annex B stream is scanned for picture offsets at open. Its nominal
    // cadence comes from the sequence's VUI timing, or is 25 frames per second when
    // timing is absent. Frame times are derived from display order and this cadence.
    //
    // `pictureOnly` opens the pictures alone: the reader reports no sound or subtitle track,
    // and a container that indexes its sound beside its pictures reads nothing for it. A
    // caller that wants a few frames, such as a thumbnail, then pays for those frames rather
    // than for walking the sound of a whole film.
    //
    // MPEG transport, program, and bare video streams have no index. One of up to 32 MiB is read whole
    // at open. A longer one opens from its beginning while a background thread reads the rest:
    // [[Video.Reader.frameCount]] is zero and the duration an estimate until it is done, and decoding
    // a picture past the part read so far waits for it. A stream in memory is always read whole.
    // Flash Video and Material Exchange Format files open the same way, those that hold sound alone too.
    //
    // A Matroska file can hold an ordered edition: a default list of chapters that plays parts of the file in
    // another order, some of them several times. The reader presents what that list plays as one timeline.
    // Frames, sound, subtitles and chapters are all placed on it, without a gap where parts join.
    // `storedOrder` opens the media as stored instead, and the chapters then keep their stored times.
    //
    // One program of a transport stream is indexed. Pictures damaged by
    // lost packets are left out, with those up to the next clean decode point, and the frame
    // times keep the gap. `program` selects a program by its number, as
    // [[Video.Reader.program]] lists them; zero selects the first one with decodable pictures.
    // Any other number fails with [[Core.Errors.BadParameterError]] when the stream has no such
    // program or is in a format without programs.
    //
    // ## Example
    //
    // ```swag
    // var reader = try Video.Reader.open("clip.avi")
    // var frame: Pixel.Image
    // for index in reader.frameCount()
    // {
    //     try reader.decodeFrameInto(ref frame, index)
    // }
    // ```
    func open(fileName: string, pictureOnly: bool = false, program: u32 = 0, storedOrder: bool = false)->Reader fail
    {
        var result: #returntype
        result.source = try ByteSource.openFile(fileName, .ReadWrite | .Delete)
        try result.start(fileName, pictureOnly, program, storedOrder)
        return result
    }

    // Reads the description of the tracks of `fileName`, in container order, without opening them.
    //
    // [[Video.TrackInfo.isPlayable]] tells the tracks this module decodes, and [[Video.TrackInfo.obstacle]]
    // why the others do not play, so a caller can choose before [[Video.Reader.open]] builds the indexes of the
    // file, or say why it refuses the file.
    //
    // Matroska, ISO-BMFF, AVI, ASF and MPEG transport streams describe their tracks. The metadata of the
    // container alone is read, whatever the length of the media. Program streams and Flash Video have none, and
    // the metadata of Material Exchange Format is spread over the file. Their first packets are read instead: a
    // track that starts later is not listed. Only the program that
    // [[Video.Reader.open]] selects is described. Any other format fails with [[Core.Errors.UnsupportedFormatError]].
    func readTracks(fileName: string)->Array!{TrackInfo} fail
    {
        var source   = try ByteSource.openFile(fileName, .ReadWrite | .Delete)
        var head: [SignatureBytes] u8
        let count    = try source.read(head)
        let selected = selectDecoder(fileName, head[until count])
        try source.seek(0)
        let decoder = selected ? Swag.makeInterface(null, selected.type, ITrackListDecoder) : null
        if not decoder
        {
            fail UnsupportedFormatError{"video format does not describe its tracks"}
        }

        return try decoder.readTracks(ref source)
    }

    // Opens an encoded stream held in memory, without copying it.
    //
    // `fileName` supplies an extension for streams whose first bytes identify no container, as
    // [[Video.Reader.open]] states. No file is opened. `bytes` is borrowed and
    // must stay valid and unchanged until the reader is closed. `pictureOnly`, `program` and `storedOrder`
    // have the meaning they have for [[Video.Reader.open]].
    func openMemory(fileName: string, bytes: [..] const u8, pictureOnly: bool = false, program: u32 = 0, storedOrder: bool = false)->Reader fail
        where result from bytes
    {
        var result: #returntype
        result.source = ByteSource.openMemory(bytes)
        try result.start(fileName, pictureOnly, program, storedOrder)
        return result
    }

    // Selects the decoder for `fileName`, creates its instance, and opens the source with it.
    private mtd start(fileName: string, pictureOnly: bool, program: u32, storedOrder: bool) fail
    {
        var head: [SignatureBytes] u8
        let count    = try .source.read(head)
        let selected = selectDecoder(fileName, head[until count])
        try .source.seek(0)
        if not selected
        {
            let name = unsupportedContainer(head[until count])
            if name.count
            {
                fail UnsupportedFormatError{Errors.mkString(Format.toString("video reader does not support the '%' container", name))}
            }

            fail UnsupportedFormatError{"no video decoder matches the stream"}
        }

        .format      = selected.format
        .decoderType = selected.type

        // The registry only ever holds types that implement the interface, so the table resolves.
        .decoder = unwrap Swag.makeInterface(Memory.new(selected.type), selected.type, IDecoder)
        let instance = (.decoder).buffer
        .planarDecoder     = Swag.makeInterface(instance, selected.type, IPlanarDecoder)
        .deepDecoder       = Swag.makeInterface(instance, selected.type, IDeepDecoder)
        .timedDecoder      = Swag.makeInterface(instance, selected.type, ITimedDecoder)
        .keyPictureDecoder = Swag.makeInterface(instance, selected.type, IKeyPictureDecoder)
        .timeSeekDecoder   = Swag.makeInterface(instance, selected.type, ITimeSeekDecoder)
        .deferred          = Swag.makeInterface(instance, selected.type, IDeferredDecoder)
        .programDecoder    = Swag.makeInterface(instance, selected.type, IProgramDecoder)
        if program
        {
            if not .programDecoder
            {
                fail BadParameterError{"video format has no programs to select from"}
            }

            .programDecoder.selectProgram(program)
        }

        if pictureOnly
        {
            let pictures = Swag.makeInterface(instance, selected.type, IPictureOnlyDecoder)
            pictures?.skipOtherTracks()
        }
        else
        {
            .audioDecoder     = Swag.makeInterface(instance, selected.type, IAudioDecoder)
            .subtitleDecoder  = Swag.makeInterface(instance, selected.type, ISubtitleDecoder)
            .pictureSubtitles = Swag.makeInterface(instance, selected.type, IPictureSubtitleDecoder)
        }

        if storedOrder
        {
            Swag.makeInterface(instance, selected.type, IOrderedDecoder)?.keepStoredOrder()
        }

        .info = try .decoder.open(ref .source)
        if not pictureOnly
        {
            .listDecoder = Swag.makeInterface(instance, selected.type, IContainerInfoDecoder)
            .container   = .listDecoder?.containerInfo()
        }
    }

    // Releases the decoder instance and the source when the reader leaves scope.
    mtd opDrop()
    {
        .close()
    }

    // Closes the source and releases the decoder. Repeated calls do nothing.
    mtd close()
        where ends .decoder
        where ends .source
    {
        if .decoder
        {
            let type     = unwrap .decoderType
            let instance = unwrap .decoder.buffer
            if type.opDrop
            {
                type.opDrop(instance)
            }

            Memory.free(instance, cast(u64, type.sizeof))
            .decoder           = null
            .audioDecoder      = null
            .subtitleDecoder   = null
            .pictureSubtitles  = null
            .planarDecoder     = null
            .timedDecoder      = null
            .keyPictureDecoder = null
            .timeSeekDecoder   = null
            .deferred          = null
            .programDecoder    = null
            .container         = null
            .listDecoder       = null
            .decoderType       = null
            .missingFrames.clear()
        }

        .source.close()
    }

    // Returns whether the reader still owns an open stream.
    mtd const isOpen()->bool => .decoder != null

    // Returns everything the decoder reported about the stream.
    mtd const streamInfo()->StreamInfo => .info

    // Returns the format of the opened stream.
    mtd const streamFormat()->StreamFormat => .format

    // Returns the file the reader streams, or an empty string for a memory stream.
    mtd const sourcePath()->string => .source.path()

    // Observes the version of the file this reader opened.
    //
    // The query uses the open source handle and leaves decoding at its current position.
    // Memory and closed readers fail with [[Core.Errors.BadParameterError]].
    mtd const sourceVersion()->File.Version fail => try .source.fileVersion()

    // Returns the encoded stream size in bytes, including its container and every track.
    mtd const sourceSizeBytes()->u64 => .source.size()

    // Returns the frame width the stream declares, in pixels. A decoded frame can have another one.
    mtd const width()->s32 => .info.width

    // Returns the frame height the stream declares, in pixels. A decoded frame can have another one.
    mtd const height()->s32 => .info.height

    // Returns the width the frames are meant to be shown at, or the stored width.
    //
    // A stream whose samples are not square states a size to show its pictures at that is not
    // the size it stores them in. Draw a frame into a rectangle of this shape and the picture
    // has the geometry it was mastered with; use [[Video.Reader.width]] to size a buffer. For a
    // frame of another size than the declared one, scale each side of that shape as the frame
    // scales the declared side.
    mtd const displayWidth()->s32 => .info.displayWidth ? .info.displayWidth : .info.width

    // Returns the height the frames are meant to be shown at, or the stored height.
    mtd const displayHeight()->s32 => .info.displayHeight ? .info.displayHeight : .info.height

    // Returns the exact frame rate.
    mtd const frameRate()->FrameRate => .deferred ? .deferred.frameRate() : .info.frameRate

    // Returns the number of frames, or zero when the format cannot report it.
    mtd const frameCount()->u64 => .deferred ? .deferred.frameCount() : .info.frameCount

    // Returns whether the reader still indexes the rest of the stream on another thread.
    //
    // Until this is false, the frame count can be zero, the duration an estimate, and a sound track can stop where
    // the index does. Call [[Video.Reader.audioTrack]] again to get the longer one. The answer is also false once the
    // index stopped at damage or because of [[Video.Reader.requestCancel]], and before a Matroska file, which starts
    // its index with the first frame, has decoded one.
    mtd const isIndexing()->bool => .deferred ? .deferred.isIndexing() : false

    // Waits until the stream is indexed, on other threads included.
    //
    // Then [[Video.Reader.frameCount]], the duration and the tracks no longer change until a later decode asks for
    // another part of the sound. This also waits for the sound that opening a Matroska file reads beside the
    // pictures. An index stopped by damage or by [[Video.Reader.requestCancel]] ends the wait too, and leaves the
    // frame count at zero.
    //
    // Call it from the thread that decodes. It returns at once for a stream that nothing indexes.
    mtd waitForIndex()
    {
        .deferred?.waitForIndex()
    }

    // Requests cancellation of deferred container indexing.
    //
    // This operation is safe from another thread and does nothing when the decoder has no
    // deferred work. Cancellation is permanent for this reader: close it after the interrupted
    // operation has returned.
    mtd requestCancel()
    {
        .deferred?.requestCancel()
    }

    // Returns the number of programs the stream declares, or zero in a format without programs.
    mtd const programCount()->u32 => .programDecoder ? .programDecoder.programCount() : 0

    // Returns the number of the program being read, or zero in a format without programs.
    mtd const programNumber()->u32 => .programDecoder ? .programDecoder.programNumber() : 0

    // Returns program `index` in the order the stream lists them.
    //
    // The result has number zero, which no program uses, when `index` is past the end.
    mtd const program(index: u32)->ProgramInfo => index < .programCount() ? .programDecoder!.program(index) : {}

    // Returns the number of decoded sound tracks carried by the opened stream.
    mtd const audioTrackCount()->u32 => .audioDecoder ? .audioDecoder.audioTrackCount() : 0

    // Returns sound track `index`, owned by this reader, or `null` past the end.
    //
    // The track streams from its own file cursor and remains valid until the reader is closed, or until
    // [[Video.Reader.releaseReplacedTracks]] releases it.
    //
    // While [[Video.Reader.isIndexing]] is true, the track can end before the sound of the file does, and later
    // calls give tracks with more of it or a later part. [[Audio.Voice.continueWith]] moves a voice to such a
    // track without a gap.
    mtd const audioTrack(index: u32)->maybe *const SoundFile => .audioDecoder ? .audioDecoder.audioTrack(index) : null

    // Releases the sound and subtitle tracks that this reader no longer gives, and keeps those of `playing`.
    //
    // Reading a long Matroska file replaces its tracks from time to time, and the replaced ones stay until
    // the reader is closed when nothing calls this. `playing` is the sound track that a voice still plays,
    // if any: the subtitle tracks that came with it stay too. Every other track that
    // [[Video.Reader.audioTrack]], [[Video.Reader.subtitleTrack]] and [[Video.Reader.pictureSubtitleTrack]]
    // returned before must no longer be in use, unless they still return it. Call it from the thread that
    // calls them. Pictures can be decoded on another thread meanwhile.
    mtd releaseReplacedTracks(playing: maybe *const SoundFile = null)
    {
        if .decoder and .audioDecoder
        {
            Swag.makeInterface((.decoder).buffer, unwrap .decoderType, IReplacedTracksDecoder)?.releaseReplacedTracks(playing)
        }
    }

    // Returns the number of decoded subtitle tracks carried by the opened stream.
    mtd const subtitleTrackCount()->u32 => .subtitleDecoder ? .subtitleDecoder.subtitleTrackCount() : 0

    // Returns subtitle track `index`, owned by this reader, or `null` past the end.
    //
    // The returned track remains valid until the reader is closed, or until
    // [[Video.Reader.releaseReplacedTracks]] releases it. Its cues use the same media timeline as
    // [[Video.Reader.frameTimestamp]].
    mtd const subtitleTrack(index: u32)->maybe *const Subtitle.Track => .subtitleDecoder ? .subtitleDecoder.subtitleTrack(index) : null

    // Returns the number of subtitle tracks that hold pictures instead of text.
    //
    // Matroska, MP4, MPEG program and transport streams expose Blu-ray PGS, DVD VobSub, and DVB subtitles
    // this way. While a long file is still being indexed, the tracks list the cues known so far.
    mtd const pictureSubtitleTrackCount()->u32 => .pictureSubtitles ? .pictureSubtitles.pictureSubtitleTrackCount() : 0

    // Returns picture subtitle track `index`, owned by this reader, or `null` past the end.
    //
    // The returned track remains valid until the reader is closed, or until
    // [[Video.Reader.releaseReplacedTracks]] releases it, and keeps the cues it lists. Ask again for the
    // ones indexed since. Cue times are on the timeline of [[Video.Reader.frameTimestamp]].
    mtd const pictureSubtitleTrack(index: u32)->maybe *const Subtitle.PictureTrack
    {
        return .pictureSubtitles ? .pictureSubtitles.pictureSubtitleTrack(index) : null
    }

    // Returns the number of tracks the container declares, playable or not.
    //
    // Matroska and ISO-BMFF readers describe their tracks, chapters and attachments. The count is
    // zero in every other format, and in a reader opened with `pictureOnly`. A malformed description
    // is left out, and never prevents the stream from opening.
    mtd const trackCount()->u32 => .container ? cast(u32, .container.tracks.count) : 0

    // Returns the description of track `index` in container order, or `null` past the end.
    //
    // The description is owned by this reader, like those of the methods that follow.
    mtd const track(index: u32)->maybe *const TrackInfo => index < .trackCount() ? ref .container!.tracks[index] : null

    // Returns the description of the track behind [[Video.Reader.audioTrack]] `index`.
    //
    // Returns `null` past the end, when the container does not describe its tracks, and while a
    // declared sound track holds no sound, since the others can no longer be told apart by index.
    mtd const audioTrackInfo(index: u32)->maybe *const TrackInfo
    {
        // Sound tracks are published in the order of the container list, less those without a
        // packet. A shorter list no longer says which ones it holds.
        if not .container or
           index >= .audioTrackCount() or
           .audioTrackCount() != .container.soundTracks.count
        {
            return null
        }

        return .track(.container.soundTracks[index])
    }

    // Returns the description of the track behind [[Video.Reader.subtitleTrack]] `index`, or `null` past the end.
    mtd const subtitleTrackInfo(index: u32)->maybe *const TrackInfo
    {
        if not .container or index >= .subtitleTrackCount()
        {
            return null
        }

        return .track(.container.subtitleTracks[index])
    }

    // Returns the description of the track behind [[Video.Reader.pictureSubtitleTrack]] `index`.
    //
    // Returns `null` past the end, and when the container does not describe its tracks.
    mtd const pictureSubtitleTrackInfo(index: u32)->maybe *const TrackInfo
    {
        if not .container or index >= .pictureSubtitleTrackCount()
        {
            return null
        }

        return .track(.container.pictureSubtitleTracks[index])
    }

    // Returns what the container describes, with the lists found since it was opened.
    private mtd const containerLists()->maybe *const ContainerInfo => .listDecoder ? .listDecoder.containerInfo() : .container

    // Returns the number of chapters the container declares, nested ones included.
    //
    // A Matroska file can store its chapters and attachments behind its media without saying so. They
    // are then listed once the background index of its sound and text has read the whole file, and never when it has neither.
    mtd const chapterCount()->u32
    {
        let lists = .containerLists()
        return lists ? cast(u32, lists.chapters.count) : 0
    }

    // Returns chapter `index`, or `null` past the end.
    //
    // Chapter times are on the timeline that sound and subtitle tracks share.
    // [[Video.Reader.frameAtTime]] of a start is the first picture of the chapter.
    mtd const chapter(index: u32)->maybe *const ChapterInfo => index < .chapterCount() ? ref .containerLists()!.chapters[index] : null

    // Returns the number of files attached to the container.
    mtd const attachmentCount()->u32
    {
        let lists = .containerLists()
        return lists ? cast(u32, lists.attachments.count) : 0
    }

    // Returns the description of attachment `index`, or `null` past the end.
    //
    // Opening a stream does not read the content of its attachments:
    // see [[Video.Reader.readAttachment]].
    mtd const attachment(index: u32)->maybe *const AttachmentInfo => index < .attachmentCount() ? ref .containerLists()!.attachments[index] : null

    // Reads the content of attachment `index` from byte `offset`, and returns how many bytes were read.
    //
    // The count is smaller than `buffer` only when the content ends first, and zero at its end, so
    // the caller's buffer bounds the memory a file can ask for. Reading leaves decoding where it
    // is. Fails with [[Core.Errors.BadParameterError]] when there is no such attachment.
    mtd readAttachment(index: u32, offset: u64, buffer: [..] u8)->u64 fail
    {
        let attached = .attachment(index)
        if not attached
        {
            fail BadParameterError{"video container has no attachment at this index"}
        }

        if offset >= attached.sizeBytes
        {
            return 0
        }

        let count = Math.min(buffer.count, attached.sizeBytes - offset)
        try .source.readStored(attached.offset + offset, buffer[until count])
        return count
    }

    // Returns the exact presentation time of frame `index` in seconds.
    //
    // Formats without timestamp metadata fall back to their declared frame rate.
    mtd const frameTimestamp(index: u64)->f64
    {
        if .timedDecoder
        {
            return .timedDecoder.frameTimestamp(index)
        }

        let rate = .frameRate()
        return cast(f64, index) * cast(f64, rate.denominator()) / cast(f64, rate.numerator())
    }

    // Returns indexed timing for one zero-based presentation rank, when the format preserves it.
    //
    // Outside the available index or with a format that has no diagnostics, [[Video.FrameDiagnostics.isValid]]
    // returns false. Reading diagnostics uses the in-memory index and preserves the decoder position.
    mtd const frameDiagnostics(index: u64)->FrameDiagnostics
    {
        if not .decoder or not .decoderType
        {
            return {}
        }

        let diagnostics = Swag.makeInterface((.decoder).buffer, .decoderType, IFrameDiagnostics)
        if diagnostics
        {
            return diagnostics.frameDiagnostics(index)
        }

        return {}
    }

    // Returns the picture presented at `seconds`, or the frame count past the end.
    //
    // Negative times select frame zero. Formats without timestamp metadata fall back to their
    // declared frame rate. A time beyond a known stream's duration returns its frame count.
    // Unknown-count streams saturate when the time maps beyond the largest representable index.
    mtd const frameAtTime(seconds: f64)->u64
    {
        if seconds != seconds or seconds < 0
        {
            return 0
        }

        let count = .frameCount()
        let rate  = .frameRate()
        if .timedDecoder
        {
            if not count and rate.isValid()
            {
                let frame = seconds * cast(f64, rate.numerator()) / cast(f64, rate.denominator())
                if not Math.isFinite(frame) or frame >= cast(f64, Swag.U64.Max)
                {
                    return Swag.U64.Max
                }
            }

            return .timedDecoder.frameAtTime(seconds)
        }

        if count and seconds >= .durationInSeconds()
        {
            return count
        }

        if not Math.isFinite(seconds) or not rate.isValid()
        {
            return count ? count : Swag.U64.Max
        }

        let frame = seconds * cast(f64, rate.numerator()) / cast(f64, rate.denominator())
        if not Math.isFinite(frame) or frame >= cast(f64, Swag.U64.Max)
        {
            return count ? count : Swag.U64.Max
        }

        // Round-trip exact frame timestamps back to their index after floating-point division.
        var index = cast(u64, frame)
        if index and seconds < .frameTimestamp(index)
        {
            index -= 1
        }
        else if index < Swag.U64.Max and seconds >= .frameTimestamp(index + 1)
        {
            index += 1
        }

        return count ? Math.min(index, count) : index
    }

    // Returns whether this stream can be decoded without converting its pictures to RGB.
    //
    // See [[Video.Reader.decodeFramePlanesInto]] for what that is worth.
    mtd const hasPlanarFrames()->bool => .planarDecoder != null and .planarDecoder.hasPlanarFrames()

    // Decodes frame `index` into `target` in the codec's own planar layout.
    //
    // Converting a picture to packed RGB is, at high resolutions, the most expensive stage of
    // decoding it, and a consumer that draws through a renderer does not need it: hand the
    // view from [[Video.PlanarFrame.view]] to [[Pixel.IRenderer.addImage]] or
    // [[Pixel.IRenderer.updateTexture]]. `target` takes the size the picture is coded at, and keeps
    // its storage across calls, so decoding a whole stream allocates one picture.
    //
    // Fails on a stream whose codec does not produce planar pictures; ask
    // [[Video.Reader.hasPlanarFrames]] first. A damaged frame fails as it does for
    // [[Video.Reader.decodeFrameInto]].
    mtd decodeFramePlanesInto(target: *PlanarFrame, index: u64) fail
        where lends target
        where ends .missingFrames
        where ends .source
        where ends target
        where target apart from me
    {
        try .decodePlanarInto(target, index)
        target.color.complete(ref .info.color)
    }

    // Decodes frame `index` into `target` at the precision of its codec, with its alpha if it has some.
    //
    // It is [[Video.Reader.decodeFramePlanesInto]] for a caller that measures, grades or encodes the
    // picture: ten and twelve-bit samples keep every bit, and a PQ or HLG picture keeps its curve. Alpha
    // comes from ProRes 4444. `target.color` tells what the stream and its container declare, and
    // [[Video.DeepFrame.convertToLinear]] converts a high dynamic range picture to light.
    //
    // Fails as that method does.
    mtd decodeFrameDeepInto(target: *DeepFrame, index: u64) fail
        where ends .missingFrames
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
        where ends .source
        where target.alpha apart from me
        where target.chromaB apart from me
        where target.chromaR apart from me
        where target.luma apart from me
    {
        try .decodePlanarInto(target, index)
        target.color.complete(ref .info.color)
    }

    private mtd decodePlanarInto!{T}(target: *T, index: u64) fail
    {
        if not .decoder
        {
            fail BadParameterError{"video reader has no open stream"}
        }

        if not .planarDecoder
        {
            fail UnsupportedFormatError{"video stream does not decode to planar pictures"}
        }

        let count = .frameCount()
        if count and index >= count
        {
            fail BadParameterError{"video frame index exceeds the stream frame count"}
        }

        try .rejectMissing(index)
        try .decoder.seekFrame(ref .source, index)
        .refreshDeferredInfo()
        var problem: Swag.Error
        catch .decodePlanarPicture(target) into problem
        if not .hasPlanarFrames()
        {
            // The layout is refused, whatever the picture is worth.
            try raiseDecodeError(problem)
            return
        }

        try .settleFrame(problem, index)
    }

    // Decodes the picture the decoder stands on.
    private mtd decodePlanarPicture!{T}(target: *T) fail
    {
        #static if T == PlanarFrame
        {
            try .planarDecoder!.decodeFramePlanes(ref .source, target)
        }
        else
        {
            if .deepDecoder
            {
                try .deepDecoder.decodeFrameDeep(ref .source, target)
                return
            }

            // A picture that fails is still worth what it decoded.
            defer target.widen(ref target.narrow)
            try .planarDecoder!.decodeFramePlanes(ref .source, ref target.narrow)
        }
    }

    // Decodes the picture that stands for `seconds` at the least cost: a clean decode point near it.
    //
    // The result is not frame `frameAtTime(seconds)`. A container that indexes its clean points
    // gives the last one at or before `seconds`, read without the frames between it and that time
    // or after it; across a network share that is the difference between a tenth of a second and
    // several seconds of the film. Any other stream decodes the first clean point at or after the
    // frame at that time. This is the picture a thumbnail or a chapter mark wants.
    mtd decodeKeyPicture(seconds: f64)->Image fail
        where ends .missingFrames
        where ends .source
    {
        if not .decoder
        {
            fail BadParameterError{"video reader has no open stream"}
        }

        var result: #returntype
        if .keyPictureDecoder and (try .keyPictureDecoder.seekKeyPicture(ref .source, seconds))
        {
            .refreshDeferredInfo()
            var problem: Swag.Error
            catch .decoder.decodeFrame(ref .source, ref result) into problem
            try raiseDecodeError(problem)
            return result
        }

        let count = .frameCount()
        var index = .frameAtTime(seconds)
        if count
        {
            index = Math.min(index, count - 1)
        }

        let sync = .syncFrameAt(index)
        if sync >= index and (not count or sync < count)
        {
            let indexed = Swag.makeInterface((.decoder).buffer, unwrap .decoderType, ISyncPictureDecoder)
            if indexed and (try indexed.decodeSyncPicture(ref .source, sync, ref result))
            {
                return result
            }

            index = sync
        }

        try .decodeFrameInto(ref result, index)
        return result
    }

    // Returns the first frame at or after `index` that decodes without any earlier frame.
    //
    // See [[Video.IDecoder.syncFrameAt]]; the result is the frame count when none remains.
    mtd const syncFrameAt(index: u64)->u64 => .decoder?.syncFrameAt(index) orelse 0

    // Returns the stream duration in seconds, or zero when the format cannot report it.
    mtd const durationInSeconds()->f64
    {
        if .deferred
        {
            return .deferred.durationInSeconds()
        }

        let rate = .frameRate()
        if not rate.isValid()
        {
            return 0
        }

        return cast(f64, .frameCount()) * cast(f64, rate.denominator()) / cast(f64, rate.numerator())
    }

    // Decodes frame `index` into an owned RGB8 image.
    //
    // `index` is zero-based. Prefer [[Video.Reader.decodeFrameInto]] when decoding more than
    // one frame: it reuses the pixel storage instead of allocating a frame every time.
    mtd decodeFrame(index: u64)->Image fail
        where ends .missingFrames
        where ends .source
    {
        var result: #returntype
        try .decodeFrameInto(ref result, index)
        return result
    }

    // Decodes frame `index` into `target`, reusing its pixel storage when it matches the size of the frame.
    //
    // `target` takes the size the picture is coded at, which can change from one frame to the next.
    //
    // Decoding frames in order never seeks and never rereads what it already read, so a player
    // costs one frame of memory and one frame of work per displayed frame, whatever the length
    // of the stream. Fails past the end of the stream, which is how the end of a stream with an
    // unknown frame count is reached. Failing to decode a damaged picture may leave
    // a matching destination partially written.
    //
    // A frame whose picture is damaged fails with the cause, and the frames that follow it fail up
    // to the next one that decodes on its own. Decoding resumes there, or anywhere outside that
    // range, on this same reader.
    //
    // A file cut in the middle of a group starts with frames whose references are not in it. The
    // first picture that decodes on its own stands for them: [[Video.Reader.syncFrameAt]] of zero
    // tells which one that is.
    //
    // ## Example
    //
    // ```swag
    // var index = 0_u64
    // while index < reader.frameCount()
    // {
    //     var problem: Swag.Error
    //     catch reader.decodeFrameInto(ref frame, index) into problem
    //     let next = reader.missingFramesAt(index).end
    //     if next == index
    //     {
    //         try problem.raise()
    //     }
    //
    //     index = Math.max(next, index + 1)
    // }
    // ```
    mtd decodeFrameInto(target: *Image, index: u64) fail
        where ends .missingFrames
        where ends .source
        where ends target
        where target apart from me
    {
        if not .decoder
        {
            fail BadParameterError{"video reader has no open stream"}
        }

        let count = .frameCount()
        if count and index >= count
        {
            fail BadParameterError{"video frame index exceeds the stream frame count"}
        }

        try .rejectMissing(index)
        try .decoder.seekFrame(ref .source, index)
        .refreshDeferredInfo()
        var problem: Swag.Error
        catch .decoder.decodeFrame(ref .source, target) into problem
        try .settleFrame(problem, index)
    }

    // Decodes the frame presented at `seconds` into `target`, without waiting for the index of the stream.
    //
    // A long transport stream has no index of its own: the reader opens its beginning and indexes the
    // rest in the background. A frame past that part has no known rank, so
    // [[Video.Reader.decodeFrameInto]] waits for everything before it to be read. This method finds
    // the frame from the times around it instead, and reads a few megabytes wherever it lies. The
    // position it returns is then provisional, and [[Video.Reader.resolvePosition]] makes it final later.
    //
    // In every other stream, and in the part already indexed, the result is the frame
    // [[Video.Reader.frameAtTime]] returns, and its position is final. Negative times give the first
    // frame, and times past the end the last one.
    //
    // A time is close to the wanted one, and not exact, past a break in the clock of the stream. A damaged
    // frame fails as it does for [[Video.Reader.decodeFrameInto]]. When its position is provisional,
    // [[Video.Reader.missingFramesAt]] does not record it.
    mtd decodeFrameNear(target: *Image, seconds: f64)->FramePosition fail
        where ends .missingFrames
        where ends .source
        where ends target
        where target apart from me
    {
        var position: FramePosition
        if try .seekProvisional(seconds, ref position)
        {
            var problem: Swag.Error
            catch .decoder!.decodeFrame(ref .source, target) into problem
            try raiseDecodeError(problem)
            return position
        }

        try .decodeFrameInto(target, position.index)
        return .finalPosition(position.index)
    }

    // Decodes the frame presented at `seconds` into `target` in the codec's own planar layout.
    //
    // See [[Video.Reader.decodeFrameNear]] for which frame that is and what the position means, and
    // [[Video.Reader.decodeFramePlanesInto]] for the layout.
    mtd decodeFramePlanesNear(target: *PlanarFrame, seconds: f64)->FramePosition fail
        where lends target
        where ends .missingFrames
        where ends .source
        where ends target
        where target apart from me => try .decodePlanarNear(target, seconds)

    // Decodes the frame presented at `seconds` into `target` at the precision of its codec.
    //
    // See [[Video.Reader.decodeFrameNear]] for which frame that is and what the position means, and
    // [[Video.Reader.decodeFrameDeepInto]] for the layout.
    mtd decodeFrameDeepNear(target: *DeepFrame, seconds: f64)->FramePosition fail
        where ends .missingFrames
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
        where ends .source
        where target.alpha apart from me
        where target.chromaB apart from me
        where target.chromaR apart from me
        where target.luma apart from me => try .decodePlanarNear(target, seconds)

    private mtd decodePlanarNear!{T}(target: *T, seconds: f64)->FramePosition fail
    {
        var position: FramePosition
        if .hasPlanarFrames() and (try .seekProvisional(seconds, ref position))
        {
            var problem: Swag.Error
            catch .decodePlanarPicture(target) into problem
            try raiseDecodeError(problem)
            target.color.complete(ref .info.color)
            return position
        }

        position.index = .wantedFrame(seconds)
        try .decodePlanarInto(target, position.index)
        target.color.complete(ref .info.color)
        return .finalPosition(position.index)
    }

    // Returns `position` with its final rank and time once the stream is indexed that far.
    //
    // Until then, the result is `position` itself, still provisional. A final position does not change
    // any more. This method reads nothing and does not move the decoder, so a player can call it on
    // each tick. Fails with the reason when the reader cannot index the stream up to the frame.
    mtd const resolvePosition(position: FramePosition)->FramePosition fail
    {
        return position.isProvisional and .timeSeekDecoder ? try .timeSeekDecoder.resolvePosition(position) : position
    }

    // Seeks to a time that no rank stands for yet. Otherwise, `position` receives the rank to decode.
    private mtd seekProvisional(seconds: f64, position: *FramePosition)->bool fail
    {
        if not .decoder
        {
            fail BadParameterError{"video reader has no open stream"}
        }

        if .timeSeekDecoder and seconds > 0
        {
            if try .timeSeekDecoder.seekTime(ref .source, seconds, position)
            {
                return true
            }

            .refreshDeferredInfo()
        }

        position.index = .wantedFrame(seconds)
        return false
    }

    private mtd const wantedFrame(seconds: f64)->u64
    {
        let index = .frameAtTime(seconds)
        let count = .frameCount()
        return count ? Math.min(index, count - 1) : index
    }

    private mtd const finalPosition(index: u64)->FramePosition => {index: index, seconds: .frameTimestamp(index)}

    // Returns the range of frames around `index` that are known to have no picture.
    //
    // [[Video.Reader.decodeFrameInto]] and [[Video.Reader.decodeFramePlanesInto]] record a range
    // when a frame turns out to be damaged. It reaches up to the next frame that a clean decode
    // can show, and grows when that one is damaged too. Frames nobody asked for are not in it, so a
    // damaged part that no decode has met is not known yet.
    //
    // `end` is the frame to go on with, and the frame count when none is left. For a frame that is
    // not known to be missing, the range is empty and both its bounds are `index`. A failure that
    // leaves it so is not about the picture, and the reader has nowhere to go on: it was closed or
    // cancelled, or the container cannot be read further.
    // [[Video.Reader.frameTimestamp]] converts the bounds to a time range. A range that reaches the
    // frame count lasts to the end of the stream.
    mtd const missingFramesAt(index: u64)->FrameRange
    {
        for range in .missingFrames where range.first <= index and index < range.end
        {
            return range
        }

        return {index, index}
    }

    private mtd const rejectMissing(index: u64) fail
    {
        if not .missingFramesAt(index).isEmpty()
        {
            fail InvalidFormatError{"video frame is damaged or predicts from a damaged one"}
        }
    }

    // Records the frames that a decoding error takes with it, and raises that error.
    private mtd settleFrame(problem: Swag.Error, index: u64) fail
    {
        // A stream without a frame count ends by failing, and that is not a damaged picture.
        let cause     = problem.value()
        let isCounted = .deferred != null or .frameCount() != 0
        if cause is LostPictureError
        {
            .addMissing({index, index + 1})
        }
        else if isCounted and (cause is InvalidFormatError or cause is UnsupportedFormatError or cause is OverflowError)
        {
            .addMissing({index, Math.max(.syncFrameAt(index + 1), index + 1)})
        }

        try raiseDecodeError(problem)
    }

    // Raises the error of a decode, if any, with a type that callers know.
    private func raiseDecodeError(problem: Swag.Error) fail
    {
        if problem.value() is LostPictureError
        {
            fail InvalidFormatError{"video frame has no picture in the stream"}
        }

        try problem.raise()
    }

    // Adds a range to the missing ones, and joins those it touches.
    private mtd addMissing(range: FrameRange)
    {
        var added = range
        var at    = 0_u64
        while at < .missingFrames.count and .missingFrames[at].end < added.first
        {
            at += 1
        }

        while at < .missingFrames.count and .missingFrames[at].first <= added.end
        {
            added.first = Math.min(added.first, .missingFrames[at].first)
            added.end   = Math.max(added.end, .missingFrames[at].end)
            .missingFrames.removeAtOrdered(at)
        }

        .missingFrames.insertAt(at, added)
    }

    private mtd refreshDeferredInfo()
    {
        if not .deferred
        {
            return
        }

        .info.frameCount = .deferred.frameCount()
        .info.frameRate  = .deferred.frameRate()
    }
}
