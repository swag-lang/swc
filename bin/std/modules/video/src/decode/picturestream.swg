//! Format: Format-neutral coded picture track.
//! Supported: Opening, extending, replacing, seeking, and decoding indexed H.264, H.265, MPEG-1, MPEG-2, MPEG-4 Part 2, RealVideo 4, VP8, VP9, AV1 and ProRes picture tracks through one surface.
//! Not supported: This file does not decode or encode a concrete picture format.
//! Role: This file owns which coded picture format a container opened, so no reader has to ask.
//
#global internal

using Core, Core.Errors, Pixel

// Which coded picture format a container named.
const PictureAvc       = 0_u32
const PictureHevc      = 1_u32
const PictureMpeg4     = 2_u32
const PictureRealVideo = 3_u32
const PictureVp8       = 4_u32
const PictureVp9       = 5_u32
const PictureMpeg2     = 6_u32
const PictureProRes    = 7_u32
const PictureAv1       = 8_u32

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
func pictureDisplaySize(width, height: s32, aspectWidth, aspectHeight: u32)->{ width, height: s32 }
{
    if width <= 0 or height <= 0 or not aspectWidth or not aspectHeight
    {
        return {width: 0, height: 0}
    }

    let codedWidth  = cast(u64, width) * aspectWidth
    let codedHeight = cast(u64, height) * aspectHeight
    if codedWidth == codedHeight
    {
        return {width: 0, height: 0}
    }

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
    avc:                H264.AvcStream
    hevc:               Hevc.HevcStream
    mpeg4:              Mpeg4.Mpeg4Stream
    realvideo:          RealVideo.Stream
    vp8:                Vp8.Stream
    vp9:                Vp9.Stream
    av1:                Av1.Stream
    mpeg2:              Mpeg2.Mpeg2Stream
    prores:             ProRes.Stream
    kind:               u32
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
}

impl PictureStream
{
    // Applies a pixel aspect ratio without changing the coded frame dimensions. A zero ratio
    // means the caller has no container override and the codec ratio is used.
    mtd const displaySize(width, height: s32, aspectWidth = 0, aspectHeight = 0)->{ width, height: s32 }
    {
        let ratioWidth  = aspectWidth ? aspectWidth : .sampleAspectWidth
        let ratioHeight = aspectHeight ? aspectHeight : .sampleAspectHeight
        return pictureDisplaySize(width, height, ratioWidth, ratioHeight)
    }

    // Configures the decoder from the container's decoder configuration record and installs the
    // access units of the track. `kind` selects the codec and its configuration format.
    // `prefix` is what the container took off the front of every stored frame, if it did.
    // VP8, VP9 and AV1 check the dimensions from the container against the raw pictures, and VP9, AV1
    // and ProRes use the container's `matrixCoefficients` for pictures that declare none.
    mtd open(kind: u32, config: [..] const u8, frames: [..] const SampleEntry, prefix: [..] const u8, width = 0_s32, height = 0_s32, undisplayed: [..] const SampleEntry = [], matrixCoefficients = UnspecifiedMatrix) fail
    {
        .kind = kind
        if kind == PictureVp8
        {
            try .vp8.open(frames, prefix, width, height, undisplayed)
            return
        }

        if kind == PictureVp9
        {
            var declared = Vp9.readCodecFeatures(config)
            declared.matrixCoefficients = matrixCoefficients
            try .vp9.open(frames, prefix, declared, width, height, undisplayed)
            return
        }

        if kind == PictureAv1
        {
            // Early writers left the record out, and every key packet repeats what it holds.
            var declared = config.count ? try Av1.readConfigurationRecord(config) : Av1.Configuration{}
            declared.matrixCoefficients = matrixCoefficients
            try .av1.open(frames, prefix, #move declared, width, height, undisplayed)
            return
        }

        if kind == PictureProRes
        {
            try .prores.open(config, frames, prefix, matrixCoefficients)
            return
        }

        var owned: Array!{SampleEntry}
        owned.add(frames)
        switch kind
        {
        case PictureHevc:
            .hevc.prefix.clear()
            .hevc.prefix.add(prefix)
            try .hevc.open(config, #move owned)
            .sampleAspectWidth  = .hevc.sampleAspectWidth
            .sampleAspectHeight = .hevc.sampleAspectHeight

        case PictureRealVideo:
            .realvideo.prefix.clear()
            .realvideo.prefix.add(prefix)
            try .realvideo.open(config, #move owned)

        case PictureMpeg4:
            .mpeg4.prefix.clear()
            .mpeg4.prefix.add(prefix)
            try .mpeg4.open(config, #move owned)

        case PictureMpeg2:
            .mpeg2.prefix.clear()
            .mpeg2.prefix.add(prefix)
            try .mpeg2.open(config, #move owned)
            .sampleAspectWidth  = .mpeg2.sampleAspectWidth
            .sampleAspectHeight = .mpeg2.sampleAspectHeight

        default:
            .avc.prefix.clear()
            .avc.prefix.add(prefix)
            try .avc.open(config, #move owned)
            .sampleAspectWidth  = .avc.sampleAspectWidth
            .sampleAspectHeight = .avc.sampleAspectHeight
        }
    }

    // Configures the decoder for access units stored as start-code-delimited units.
    //
    // `config` is an `avcC` record for H.264 and length-prefixed parameter sets for H.265. When
    // the picture parameter set `pictureSetId` changes along the stream, `pictureSets` holds its
    // opening definition followed by every later one; it is empty when no set changes.
    mtd openAnnexB(kind: u32, config: [..] const u8, frames: #move Array!{SampleEntry}, pictureSets: [..] const AnnexPictureSet, pictureSetId: u32) fail
    {
        .kind = kind
        if kind == PictureHevc
        {
            // The H.265 configuration already installs the opening definition.
            .hevc.annexPpsId = Swag.U32.Max
            .hevc.annexPpsChanges.clear()
            if pictureSets.count
            {
                .hevc.annexPpsId = pictureSetId
                .hevc.annexPpsChanges.add(pictureSets[1 until pictureSets.count])
            }

            try .hevc.open(config, #move frames, readsAnnexB: true)
            .sampleAspectWidth  = .hevc.sampleAspectWidth
            .sampleAspectHeight = .hevc.sampleAspectHeight
            return
        }

        .avc.readsAnnexB = true
        .avc.annexPpsChanges.clear()
        .avc.annexPpsChanges.add(pictureSets)
        try .avc.open(config, #move frames)
        .sampleAspectWidth  = .avc.sampleAspectWidth
        .sampleAspectHeight = .avc.sampleAspectHeight
    }

    // Extends the container window with access units the reader has since indexed.
    mtd appendFrames(frames: [..] const SampleEntry, undisplayed: [..] const SampleEntry = []) fail
    {
        switch .kind
        {
        case PictureHevc:      try .hevc.appendFrames(frames)
        case PictureMpeg4:     try .mpeg4.appendFrames(frames)
        case PictureRealVideo: try .realvideo.appendFrames(frames)
        case PictureVp8:       try .vp8.packets.appendFrames(frames, undisplayed)
        case PictureVp9:       try .vp9.packets.appendFrames(frames, undisplayed)
        case PictureAv1:       try .av1.packets.appendFrames(frames, undisplayed)
        case PictureMpeg2:     try .mpeg2.appendFrames(frames)
        case PictureProRes:    try .prores.packets.appendFrames(frames, [])
        default:               try .avc.appendFrames(frames)
        }
    }

    // Replaces the container window while keeping the configured decoder.
    mtd replaceFrames(frames: [..] const SampleEntry, undisplayed: [..] const SampleEntry = []) fail
    {
        if .kind == PictureVp8
        {
            try .vp8.packets.replaceFrames(frames, undisplayed)
            return
        }

        if .kind == PictureVp9
        {
            try .vp9.packets.replaceFrames(frames, undisplayed)
            return
        }

        if .kind == PictureAv1
        {
            try .av1.packets.replaceFrames(frames, undisplayed)
            return
        }

        if .kind == PictureProRes
        {
            try .prores.packets.replaceFrames(frames, [])
            return
        }

        var owned: Array!{SampleEntry}
        owned.add(frames)
        switch .kind
        {
        case PictureHevc:      try .hevc.replaceFrames(#move owned)
        case PictureMpeg4:     try .mpeg4.replaceFrames(#move owned)
        case PictureRealVideo: try .realvideo.replaceFrames(#move owned)
        case PictureMpeg2:     try .mpeg2.replaceFrames(#move owned)
        default: try .avc.replaceFrames(#move owned)
        }
    }

    // Frame width, in pixels, after the stream's own cropping.
    mtd const width()->s32
    {
        if .kind == PictureHevc
        {
            return .hevc.width
        }

        if .kind == PictureRealVideo
        {
            return .realvideo.width
        }

        if .kind == PictureMpeg4
        {
            return .mpeg4.width
        }

        if .kind == PictureVp8
        {
            return .vp8.width
        }

        if .kind == PictureVp9
        {
            return .vp9.width
        }

        if .kind == PictureAv1
        {
            return .av1.width
        }

        if .kind == PictureMpeg2
        {
            return .mpeg2.width
        }

        if .kind == PictureProRes
        {
            return .prores.width
        }

        return .avc.width
    }

    // Frame height, in pixels, after the stream's own cropping.
    mtd const height()->s32
    {
        if .kind == PictureHevc
        {
            return .hevc.height
        }

        if .kind == PictureRealVideo
        {
            return .realvideo.height
        }

        if .kind == PictureMpeg4
        {
            return .mpeg4.height
        }

        if .kind == PictureVp8
        {
            return .vp8.height
        }

        if .kind == PictureVp9
        {
            return .vp9.height
        }

        if .kind == PictureAv1
        {
            return .av1.height
        }

        if .kind == PictureMpeg2
        {
            return .mpeg2.height
        }

        if .kind == PictureProRes
        {
            return .prores.height
        }

        return .avc.height
    }

    // Number of access units the stream currently holds.
    mtd const frameCount()->u64
    {
        if .kind == PictureHevc
        {
            return .hevc.frames.count
        }

        if .kind == PictureRealVideo
        {
            return .realvideo.sampleAtRank.count
        }

        if .kind == PictureMpeg4
        {
            return .mpeg4.frameCount()
        }

        if .kind == PictureVp8
        {
            return .vp8.packets.samples.count
        }

        if .kind == PictureVp9
        {
            return .vp9.packets.samples.count
        }

        if .kind == PictureAv1
        {
            return .av1.packets.samples.count
        }

        if .kind == PictureMpeg2
        {
            return .mpeg2.frames.count
        }

        if .kind == PictureProRes
        {
            return .prores.packets.samples.count
        }

        return .avc.frames.count
    }

    // Returns the container presentation timestamp of one display-order picture.
    mtd const presentationTimeAtRank(rank: u64)->s64
    {
        if .kind == PictureHevc
        {
            return .hevc.presentationTimeAtRank(rank)
        }

        if .kind == PictureRealVideo
        {
            return .realvideo.presentationTimeAtRank(rank)
        }

        if .kind == PictureMpeg4
        {
            return .mpeg4.presentationTimeAtRank(rank)
        }

        if .kind == PictureVp8
        {
            return .vp8.packets.presentationTimeAtRank(rank)
        }

        if .kind == PictureVp9
        {
            return .vp9.packets.presentationTimeAtRank(rank)
        }

        if .kind == PictureAv1
        {
            return .av1.packets.presentationTimeAtRank(rank)
        }

        if .kind == PictureMpeg2
        {
            return .mpeg2.presentationTimeAtRank(rank)
        }

        if .kind == PictureProRes
        {
            return .prores.packets.presentationTimeAtRank(rank)
        }

        return .avc.presentationTimeAtRank(rank)
    }

    // Returns the first display rank at or after `rank` whose sample starts a clean decode.
    mtd const syncRankAt(rank: u64)->u64
    {
        if .kind == PictureHevc
        {
            return .hevc.syncRankAt(rank)
        }

        if .kind == PictureRealVideo
        {
            return .realvideo.syncRankAt(rank)
        }

        if .kind == PictureMpeg4
        {
            return .mpeg4.syncRankAt(rank)
        }

        if .kind == PictureVp8
        {
            return .vp8.packets.syncRankAt(rank)
        }

        if .kind == PictureVp9
        {
            return .vp9.packets.syncRankAt(rank)
        }

        if .kind == PictureAv1
        {
            return .av1.packets.syncRankAt(rank)
        }

        if .kind == PictureMpeg2
        {
            return .mpeg2.syncRankAt(rank)
        }

        if .kind == PictureProRes
        {
            return .prores.syncRankAt(rank)
        }

        return .avc.syncRankAt(rank)
    }

    // Positions the stream so the next decoded picture has display rank `rank`.
    mtd seekTo(rank: u64)
    {
        if .kind == PictureHevc
        {
            .hevc.seekTo(rank)
        }
        else if .kind == PictureRealVideo
        {
            .realvideo.seekTo(rank)
        }
        else if .kind == PictureMpeg4
        {
            .mpeg4.seekTo(rank)
        }
        else if .kind == PictureVp8
        {
            .vp8.packets.seekTo(rank)
        }
        else if .kind == PictureVp9
        {
            .vp9.packets.seekTo(rank)
        }
        else if .kind == PictureAv1
        {
            .av1.packets.seekTo(rank)
        }
        else if .kind == PictureMpeg2
        {
            .mpeg2.seekTo(rank)
        }
        else if .kind == PictureProRes
        {
            .prores.packets.seekTo(rank)
        }
        else
        {
            .avc.seekTo(rank)
        }
    }

    // Decodes the picture with the current display rank and converts it to packed colour.
    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        switch .kind
        {
        case PictureHevc:      try .hevc.decodeNext(source, target)
        case PictureMpeg4:     try .mpeg4.decodeNext(source, target)
        case PictureRealVideo: try .realvideo.decodeNext(source, target)
        case PictureVp8:       try .vp8.decodeNext(source, target)
        case PictureVp9:       try .vp9.decodeNext(source, target)
        case PictureAv1:       try .av1.decodeNext(source, target)
        case PictureMpeg2:     try .mpeg2.decodeNext(source, target)
        case PictureProRes:    try .prores.decodeNext(source, target)
        default:               try .avc.decodeNext(source, target)
        }
    }

    // Decodes the picture with the current display rank and hands over its planes unconverted.
    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        switch .kind
        {
        case PictureHevc:      try .hevc.decodeNextPlanes(source, target)
        case PictureMpeg4:     try .mpeg4.decodeNextPlanes(source, target)
        case PictureRealVideo: try .realvideo.decodeNextPlanes(source, target)
        case PictureVp8:       try .vp8.decodeNextPlanes(source, target)
        case PictureVp9:       try .vp9.decodeNextPlanes(source, target)
        case PictureAv1:       try .av1.decodeNextPlanes(source, target)
        case PictureMpeg2:     try .mpeg2.decodeNextPlanes(source, target)
        case PictureProRes:    try .prores.decodeNextPlanes(source, target)
        default:               try .avc.decodeNextPlanes(source, target)
        }
    }

    // Releases every picture waiting for its display turn.
    mtd releasePending()
    {
        if .kind == PictureHevc
        {
            .hevc.releasePending()
        }
        else if .kind == PictureRealVideo
        {
            .realvideo.releasePending()
        }
        else if .kind == PictureMpeg4
        {
            .mpeg4.releasePending()
        }
        else if .kind == PictureMpeg2
        {
            .mpeg2.releasePending()
        }
        else if .kind != PictureVp8 and
                .kind != PictureVp9 and
                .kind != PictureAv1 and
                .kind != PictureProRes
        {
            .avc.releasePending()
        }
    }
}
