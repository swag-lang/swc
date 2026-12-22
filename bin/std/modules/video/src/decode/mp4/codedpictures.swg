#global namespace Mp4

using Core, Pixel

// The coded track of an ISO-BMFF video. Its sample entries select the codec.
#[Swag.NoCopy]
internal struct CodedPictures
{
    avc:                H264.AvcStream
    hevc:               Hevc.HevcStream
    mpeg2:              Mpeg2.Mpeg2Stream
    mpeg4:              Mpeg4.Mpeg4Stream
    vp9:                Vp9.Stream
    av1:                Av1.Stream
    prores:             ProRes.Stream
    kind:               u32 = PictureAvc
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
}

impl CodedPictures
{
    mtd open(track: *const Track, frames: #move Array!{SampleEntry}) fail
    {
        .kind = track.pictureKind()
        let config = track.videoConfig.toSlice()
        switch .kind
        {
        case PictureVp9:
            var declared = try Vp9.readConfigurationRecord(config)
            if track.colorDescription.kind != .None and track.colorDescription.matrix != UnspecifiedMatrix
            {
                declared.matrixCoefficients = track.colorDescription.matrix
            }

            try .vp9.open(frames.toSlice(), [], declared, track.width, track.height)

        case PictureAv1:
            var declared = try Av1.readConfigurationRecord(config)
            if track.colorDescription.kind != .None
            {
                declared.matrixCoefficients = track.colorDescription.matrix
            }

            try .av1.open(frames.toSlice(), [], #move declared, track.width, track.height)

        case PictureProRes:
            let declared = track.colorDescription.kind != .None ? track.colorDescription.matrix : UnspecifiedMatrix
            try .prores.open(config, frames.toSlice(), [], declared)

        case PictureHevc:
            try .hevc.open(config, #move frames)
            .sampleAspectWidth  = .hevc.sampleAspectWidth
            .sampleAspectHeight = .hevc.sampleAspectHeight

        case PictureMpeg2:
            try .mpeg2.open(config, #move frames)
            .sampleAspectWidth  = .mpeg2.sampleAspectWidth
            .sampleAspectHeight = .mpeg2.sampleAspectHeight

        case PictureMpeg4:
            try .mpeg4.open(config, #move frames)
            .sampleAspectWidth  = .mpeg4.decoder.layer.sampleAspectWidth
            .sampleAspectHeight = .mpeg4.decoder.layer.sampleAspectHeight

        default:
            try .avc.open(config, #move frames)
            .sampleAspectWidth  = .avc.sampleAspectWidth
            .sampleAspectHeight = .avc.sampleAspectHeight
        }
    }

    mtd const width()->s32
    {
        switch .kind
        {
        case PictureVp9:    return .vp9.width
        case PictureAv1:    return .av1.width
        case PictureMpeg2:  return .mpeg2.width
        case PictureMpeg4:  return .mpeg4.width
        case PictureProRes: return .prores.width
        case PictureHevc:   return .hevc.width
        default:            return .avc.width
        }
    }

    mtd const height()->s32
    {
        switch .kind
        {
        case PictureVp9:    return .vp9.height
        case PictureAv1:    return .av1.height
        case PictureMpeg2:  return .mpeg2.height
        case PictureMpeg4:  return .mpeg4.height
        case PictureProRes: return .prores.height
        case PictureHevc:   return .hevc.height
        default:            return .avc.height
        }
    }

    mtd const displaySize(width, height: s32, aspectWidth, aspectHeight: u32)->{width, height: s32}
    {
        let ratioWidth  = aspectWidth ? aspectWidth : .sampleAspectWidth
        let ratioHeight = aspectHeight ? aspectHeight : .sampleAspectHeight
        return pictureDisplaySize(width, height, ratioWidth, ratioHeight)
    }

    mtd const syncRankAt(rank: u64)->u64
    {
        switch .kind
        {
        case PictureVp9:    return .vp9.packets.syncRankAt(rank)
        case PictureAv1:    return .av1.packets.syncRankAt(rank)
        case PictureMpeg2:  return .mpeg2.syncRankAt(rank)
        case PictureMpeg4:  return .mpeg4.syncRankAt(rank)
        case PictureProRes: return .prores.syncRankAt(rank)
        case PictureHevc:   return .hevc.syncRankAt(rank)
        default:            return .avc.syncRankAt(rank)
        }
    }

    mtd const sampleIndexAtRank(rank: u64)->u32
    {
        switch .kind
        {
        case PictureVp9:    return cast(u32, .vp9.packets.displayed[rank])
        case PictureAv1:    return cast(u32, .av1.packets.displayed[rank])
        case PictureMpeg2:  return .mpeg2.sampleAtRank[rank]
        case PictureMpeg4:  return .mpeg4.sampleAtRank[rank]
        case PictureProRes: return cast(u32, .prores.packets.displayed[rank])
        case PictureHevc:   return .hevc.sampleAtRank[rank]
        default:            return .avc.sampleAtRank[rank]
        }
    }

    mtd seekTo(rank: u64)
    {
        switch .kind
        {
        case PictureVp9:    .vp9.packets.seekTo(rank)
        case PictureAv1:    .av1.packets.seekTo(rank)
        case PictureMpeg2:  .mpeg2.seekTo(rank)
        case PictureMpeg4:  .mpeg4.seekTo(rank)
        case PictureProRes: .prores.packets.seekTo(rank)
        case PictureHevc:   .hevc.seekTo(rank)
        default:            .avc.seekTo(rank)
        }
    }

    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        switch .kind
        {
        case PictureVp9:    try .vp9.decodeNext(source, target)
        case PictureAv1:    try .av1.decodeNext(source, target)
        case PictureMpeg2:  try .mpeg2.decodeNext(source, target)
        case PictureMpeg4:  try .mpeg4.decodeNext(source, target)
        case PictureProRes: try .prores.decodeNext(source, target)
        case PictureHevc:   try .hevc.decodeNext(source, target)
        default:            try .avc.decodeNext(source, target)
        }
    }

    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        switch .kind
        {
        case PictureVp9:    try .vp9.decodeNextPlanes(source, target)
        case PictureAv1:    try .av1.decodeNextPlanes(source, target)
        case PictureMpeg2:  try .mpeg2.decodeNextPlanes(source, target)
        case PictureMpeg4:  try .mpeg4.decodeNextPlanes(source, target)
        case PictureProRes: try .prores.decodeNextPlanes(source, target)
        case PictureHevc:   try .hevc.decodeNextPlanes(source, target)
        default:            try .avc.decodeNextPlanes(source, target)
        }
    }
}
