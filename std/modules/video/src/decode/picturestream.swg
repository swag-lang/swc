//! Format: Format-neutral coded picture track.
//! Supported: Opening, extending, replacing, seeking, and decoding indexed H.264, H.265, MPEG-1, MPEG-2, MPEG-4 Part 2, RealVideo 4, VP8, VP9, AV1, ProRes, DNxHD and VC-1 picture tracks through one surface.
//! Not supported: This file does not decode or encode a concrete picture format. CineForm, DV and DVCPRO HD, HAP, Ut Video, `v210` and `r210`, Matroska `V_UNCOMPRESSED`, APV, MS-MPEG-4, Windows Media Video 7 and 8, Theora and VP3, VP6, VVC, EVC, Cinepak, Animation, RPZA, SMC, Sorenson Video 1 and 3, Microsoft RLE, 8BPS and Fraps stay out by choice, and readers name them.
//! Role: This file owns which coded picture format a container opened, so no reader has to ask.
//
#global internal

using Core, Core.Errors, Pixel

// Which coded picture format a container named.
enum PictureKind
{
    Avc
    Hevc
    Mpeg4
    RealVideo
    Vp8
    Vp9
    Mpeg2
    ProRes
    Av1
    Dnxhd
    Vc1
}

// The size of the decoded pictures, after the stream's own cropping, and the shape of their pixels.
struct PictureGeometry
{
    width:              s32
    height:             s32
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
}

// A part of the coded pictures of a track.
struct PictureArea
{
    x:      u32
    y:      u32
    width:  u32
    height: u32
}

impl PictureArea
{
    // Whether the part holds something, lies in a picture of `width` by `height`, and starts at a chroma sample.
    mtd const fitsIn(width, height: u32)->bool
    {
        return .width != 0 and
               .height != 0 and
               .width <= width and
               .height <= height and
               .x <= width - .width and
               .y <= height - .height and
               not ((.x | .y) & 1)
    }
}

// Selects the pictures of an indexed track by display rank.
interface IPictureTrack
{
    // Installs the window that a container holds and positions the track on its first picture. The
    // configured decoder is kept. `undisplayed` holds the samples that show no picture; formats that
    // reorder their pictures have none.
    mtd replace(frames, undisplayed: [..] const SampleEntry) fail
        where ends me

    // Extends the window with samples the reader has since indexed. A decode in flight goes on.
    mtd append(frames, undisplayed: [..] const SampleEntry) fail
        where ends me

    // Returns how many pictures the window shows.
    mtd const frameCount()->u64

    // Returns the container presentation timestamp of one display-order picture.
    mtd const presentationTimeAtRank(rank: u64)->s64

    // Returns the first display rank at or after `rank` whose sample starts a clean decode, or
    // [[IPictureTrack.frameCount]] when there is none.
    mtd const syncRankAt(rank: u64)->u64

    // Returns the decode-order sample of one display-order picture.
    mtd const sampleIndexAtRank(rank: u64)->u32

    // Makes the picture with display rank `rank` the next one to decode.
    mtd seekTo(rank: u64)

    // Releases every picture that waits for its display turn.
    mtd releasePending()
        where ends me
        where locks Core {}
}

// Reports a stored sample that shows nothing and that no other picture misses. The decode goes on
// with the next one.
struct LostPictureError
{
    using base: Swag.BaseError
}

// Decodes the pictures that an [[IPictureTrack]] selects, in display order.
interface IPictureDecoder
{
    mtd const geometry()->PictureGeometry

    // Decodes the picture with the current display rank and hands over its planes unconverted.
    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
        where ends me
        where ends source.window
        where source.window apart from me
        where me apart from source
        where ends target

    // Decodes the picture with the current display rank and converts it to packed colour.
    mtd decodeNext(source: *ByteSource, target: *Image) fail
        where ends me
        where ends source.window
        where source.window apart from me
        where me apart from source
        where ends target
        where lends target
        where target apart from me

    // Decodes the picture with the current display rank at the depth of the codec.
    mtd decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail
        where ends me
        where ends source.window
        where source.window apart from me
        where me apart from source
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
}

// Decodes the next picture of a codec that decodes eight bits.
func decodeWidened(decoder: IPictureDecoder, source: *ByteSource, target: *DeepFrame) fail
    where ends decoder
    where ends source.window
    where source.window apart from decoder
    where decoder apart from source
    where ends target.alpha
    where ends target.chromaB
    where ends target.chromaR
    where ends target.luma
{
    try decoder.decodeNextPlanes(source, ref target.narrow)
    target.widen(ref target.narrow)
}

// Decodes the next picture of a codec that has no shorter way to packed colour than its planes.
func decodeThroughPlanes(decoder: IPictureDecoder, source: *ByteSource, target: *Image) fail
{
    var planes: PlanarFrame
    try decoder.decodeNextPlanes(source, ref planes)
    planes.view().convertToRgb(target)
}

// Returns the size that the key packet `data` of a VP8, VP9 or AV1 track states, for a container
// that states none.
func statedPictureSize(kind: PictureKind, data: [..] const u8)->PictureGeometry fail
{
    if kind == .Vp9
    {
        let header = try Vp9.parseKeyFrameHeader(data)
        return {cast(s32, header.width), cast(s32, header.height)}
    }

    if kind == .Av1
    {
        return try Av1.readPictureSize(data)
    }

    // The size follows a start code, clause 9.1 of RFC 6386. Its two upper bits are a scale.
    const KeyHeaderSize = 10_u64
    if data.count < KeyHeaderSize or
       data[0] & 1 or
       data[3] != 0x9D or
       data[4] != 0x01 or
       data[5] != 0x2A
    {
        fail InvalidFormatError{"VP8 track does not start with a key picture"}
    }

    return {Math.make16(data[7], data[6]) & 0x3FFF, Math.make16(data[9], data[8]) & 0x3FFF}
}

// Returns how many processors frame threads may keep busy.
//
// Frame threads run outside the job pool, so the count follows the job workers, except on a
// two-processor host: its pool holds one worker, and two frame threads still run side by side.
func frameThreadProcessors()->u32
{
    let workers = Swag.workerCount()
    return workers == 1 and Hardware.processorCount() == 2 ? 2 : workers
}

// Converts a codec pixel aspect ratio to display dimensions, returning zero dimensions for
// square pixels so callers can preserve the StreamInfo convention.
func pictureDisplaySize(width, height: s32, aspectWidth, aspectHeight: u32)->struct { width, height: s32 }
{
    if width <= 0 or height <= 0 or not aspectWidth or not aspectHeight or aspectWidth == aspectHeight
    {
        return {width: 0, height: 0}
    }

    let codedWidth  = cast(u64, width) * aspectWidth
    let codedHeight = cast(u64, height) * aspectHeight
    if codedWidth > codedHeight
    {
        let displayWidth = (cast(u64, width) * aspectWidth + aspectHeight / 2) / aspectHeight
        if displayWidth > Swag.S32.Max
        {
            return {width: 0, height: 0}
        }

        return {width: cast(s32, displayWidth), height: height}
    }

    let displayHeight = (cast(u64, height) * aspectHeight + aspectWidth / 2) / aspectWidth
    if displayHeight > Swag.S32.Max
    {
        return {width: 0, height: 0}
    }

    return {width: width, height: cast(s32, displayHeight)}
}

// The coded picture track of one container, whichever picture codec named it.
//
// Each codec consumes indexed access units in decoding order and returns pictures in display
// order. Container readers use this dispatch for every operation on that shared contract.
#[Swag.NoCopy]
struct PictureStream
{
    avc:       H264.AvcStream
    hevc:      Hevc.HevcStream
    mpeg4:     Mpeg4.Mpeg4Stream
    realvideo: RealVideo.Stream
    vp8:       Vp8.Stream
    vp9:       Vp9.Stream
    av1:       Av1.Stream
    mpeg2:     Mpeg2.Mpeg2Stream
    prores:    ProRes.Stream
    dnxhd:     Dnxhd.Stream
    vc1:       Vc1.Vc1Stream
    kind:      PictureKind
}

impl PictureStream
{
    // Configures the decoder from the container's decoder configuration record and installs the
    // access units of the track. `kind` selects the codec and its configuration format.
    // `prefix` is what the container took off the front of every stored frame, if it did.
    // H.264 crops its last macroblocks to the dimensions from the container.
    // WMV9 pictures have no other size than the one from the container.
    // VP8, VP9 and AV1 check the dimensions from the container against the raw pictures. `color` is what the
    // container declares, for the pictures that leave it out.
    mtd open(kind: PictureKind, config: [..] const u8, frames: [..] const SampleEntry, prefix: [..] const u8, width = 0_s32, height = 0_s32, undisplayed: [..] const SampleEntry = [], color = FrameColor{}) fail
    {
        .kind = kind
        .declareColor(ref color)
        if kind == PictureKind.Vp8
        {
            try .vp8.open(frames, prefix, width, height, undisplayed)
            return
        }

        if kind == PictureKind.Vp9
        {
            try .vp9.open(frames, prefix, Vp9.readCodecFeatures(config), width, height, undisplayed)
            return
        }

        if kind == PictureKind.Av1
        {
            // Early writers left the record out, and every key packet repeats what it holds.
            var declared = config.count ? try Av1.readConfigurationRecord(config) : Av1.Configuration{}
            try .av1.open(frames, prefix, #move declared, width, height, undisplayed)
            return
        }

        if kind == PictureKind.ProRes
        {
            try .prores.open(config, frames, prefix)
            return
        }

        if kind == PictureKind.Dnxhd
        {
            try .dnxhd.open(config, frames, prefix)
            return
        }

        var owned: Array!{SampleEntry}
        owned.add(frames)
        switch kind
        {
        case .Hevc:
            .hevc.prefix.clear()
            .hevc.prefix.add(prefix)
            try .hevc.open(config, #move owned)

        case .RealVideo:
            .realvideo.prefix.clear()
            .realvideo.prefix.add(prefix)
            try .realvideo.open(config, #move owned)

        case .Mpeg4:
            .mpeg4.prefix.clear()
            .mpeg4.prefix.add(prefix)
            try .mpeg4.open(config, #move owned)

        case .Vc1:
            .vc1.decoder.containerWidth  = width
            .vc1.decoder.containerHeight = height
            .vc1.prefix.clear()
            .vc1.prefix.add(prefix)
            try .vc1.open(config, #move owned)

        case .Mpeg2:
            .mpeg2.prefix.clear()
            .mpeg2.prefix.add(prefix)
            try .mpeg2.open(config, #move owned)

        default:
            for ref decoder in .avc.decoders
            {
                decoder.containerWidth  = width
                decoder.containerHeight = height
            }

            .avc.prefix.clear()
            .avc.prefix.add(prefix)
            try .avc.open(config, #move owned, width, height)
        }
    }

    // Hands the colors a container declares to the decoder that shows its pictures.
    mtd declareColor(color: *const FrameColor)
    {
        switch .kind
        {
        case .Avc:
            .avc.output.declared = deref color

        case .Hevc:
            .hevc.output.declared = deref color

        case .Vp9:
            .vp9.output.declared = deref color

        case .Av1:
            .av1.output.declared = deref color

        case .ProRes:
            .prores.output.declared = deref color

        case .Dnxhd:
            .dnxhd.output.declared = deref color

        default:
            break     // The reader completes the pictures of the other codecs.
        }
    }

    // Configures the decoder for access units stored as start-code-delimited units.
    //
    // `config` is an `avcC` record for H.264 and length-prefixed parameter sets for H.265. When
    // a picture parameter set changes along the stream, `pictureSets` holds its opening
    // definition followed by every later one; it is empty when no set changes.
    mtd openAnnexB(kind: PictureKind, config: [..] const u8, frames: #move Array!{SampleEntry}, pictureSets: [..] const AnnexPictureSet) fail
    {
        .kind = kind
        if kind == PictureKind.Hevc
        {
            .hevc.annexSets.clear()
            .hevc.annexSets.add(pictureSets)
            try .hevc.open(config, #move frames, readsAnnexB: true)
            return
        }

        .avc.readsAnnexB = true
        .avc.annexSets.clear()
        .avc.annexSets.add(pictureSets)
        try .avc.open(config, #move frames)
    }

    // Returns what selects the pictures of the opened track.
    mtd const track()->IPictureTrack
    {
        let stream = cast #unconst(*PictureStream, me)
        switch .kind
        {
        case .Avc:       return ref stream.avc
        case .Hevc:      return ref stream.hevc
        case .Mpeg4:     return ref stream.mpeg4
        case .RealVideo: return ref stream.realvideo
        case .Mpeg2:     return ref stream.mpeg2
        case .Vp8:       return ref stream.vp8.packets
        case .Vp9:       return ref stream.vp9.packets
        case .Av1:       return ref stream.av1.packets
        case .ProRes:    return ref stream.prores.packets
        case .Dnxhd:     return ref stream.dnxhd.packets
        case .Vc1:       return ref stream.vc1
        }
    }

    // Returns what decodes the pictures of the opened track.
    mtd const decoder()->IPictureDecoder
    {
        let stream = cast #unconst(*PictureStream, me)
        switch .kind
        {
        case .Avc:       return ref stream.avc
        case .Hevc:      return ref stream.hevc
        case .Mpeg4:     return ref stream.mpeg4
        case .RealVideo: return ref stream.realvideo
        case .Mpeg2:     return ref stream.mpeg2
        case .Vp8:       return ref stream.vp8
        case .Vp9:       return ref stream.vp9
        case .Av1:       return ref stream.av1
        case .ProRes:    return ref stream.prores
        case .Dnxhd:     return ref stream.dnxhd
        case .Vc1:       return ref stream.vc1
        }
    }

    // The operations of the opened track; see [[IPictureTrack]] and [[IPictureDecoder]].

    mtd appendFrames(frames: [..] const SampleEntry, undisplayed: [..] const SampleEntry = []) fail  => try .track().append(frames, undisplayed)
    mtd replaceFrames(frames: [..] const SampleEntry, undisplayed: [..] const SampleEntry = []) fail => try .track().replace(frames, undisplayed)
    mtd const frameCount()->u64 => .track().frameCount()
    mtd const presentationTimeAtRank(rank: u64)->s64                                                 => .track().presentationTimeAtRank(rank)
    mtd const syncRankAt(rank: u64)->u64                                                             => .track().syncRankAt(rank)
    mtd const sampleIndexAtRank(rank: u64)->u32                                                      => .track().sampleIndexAtRank(rank)
    mtd seekTo(rank: u64) { .track().seekTo(rank) }

    // Returns the sample that holds the second field of one display-order picture, when it is apart, or null.
    mtd const secondFieldAt(rank: u64)->maybe *const u32 => .kind == .Hevc ? .hevc.secondFieldAt(rank) : null

    // Returns the first rank that decodes without the samples before the installed ones, when the
    // first of these comes from the middle of a track.
    mtd firstRankOfWindow(source: *ByteSource)->u64 fail
        where ends .avc => .kind == .Avc ? try .avc.firstRankOfWindow(source) : 0

    mtd releasePending() { .track().releasePending() }
    mtd decodeNext(source: *ByteSource, target: *Image) fail             => try .decoder().decodeNext(source, target)
    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail => try .decoder().decodeNextPlanes(source, target)
    mtd decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail     => try .decoder().decodeNextDeep(source, target)
    mtd const geometry()->PictureGeometry                                => .decoder().geometry()
    mtd const width()->s32                                               => .geometry().width
    mtd const height()->s32                                              => .geometry().height

    // Applies a pixel aspect ratio without changing the coded frame dimensions. A zero ratio
    // means the caller has no container override and the codec ratio is used.
    mtd const displaySize(width, height: s32, aspectWidth = 0, aspectHeight = 0)->struct { width, height: s32 }
    {
        let geometry    = .geometry()
        let ratioWidth  = aspectWidth ? aspectWidth : geometry.sampleAspectWidth
        let ratioHeight = aspectHeight ? aspectHeight : geometry.sampleAspectHeight
        return pictureDisplaySize(width, height, ratioWidth, ratioHeight)
    }
}
