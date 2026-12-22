#global namespace Mp4

using Core, Pixel

// The coded track of an ISO-BMFF video. Its sample entries select the codec.
#[Swag.NoCopy]
internal struct CodedPictures
{
    avc:                H264.AvcStream
    hevc:               Hevc.HevcStream
    mpeg2:              Mpeg2.Mpeg2Stream
    kind:               u32     // One of the picture formats of `PictureStream`.
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
}

impl CodedPictures
{
    mtd open(kind: u32, config: [..] const u8, frames: #move Array!{SampleEntry}) fail
    {
        .kind = kind
        switch kind
        {
        case PictureHevc:
            try .hevc.open(config, #move frames)
            .sampleAspectWidth  = .hevc.sampleAspectWidth
            .sampleAspectHeight = .hevc.sampleAspectHeight

        case PictureMpeg2:
            try .mpeg2.open(config, #move frames)
            .sampleAspectWidth  = .mpeg2.sampleAspectWidth
            .sampleAspectHeight = .mpeg2.sampleAspectHeight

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
        case PictureHevc:  return .hevc.width
        case PictureMpeg2: return .mpeg2.width
        default: return .avc.width
        }
    }

    mtd const height()->s32
    {
        switch .kind
        {
        case PictureHevc:  return .hevc.height
        case PictureMpeg2: return .mpeg2.height
        default: return .avc.height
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
        case PictureHevc:  return .hevc.syncRankAt(rank)
        case PictureMpeg2: return .mpeg2.syncRankAt(rank)
        default: return .avc.syncRankAt(rank)
        }
    }

    mtd const sampleIndexAtRank(rank: u64)->u32
    {
        switch .kind
        {
        case PictureHevc:  return .hevc.sampleAtRank[rank]
        case PictureMpeg2: return .mpeg2.sampleAtRank[rank]
        default: return .avc.sampleAtRank[rank]
        }
    }

    mtd seekTo(rank: u64)
    {
        switch .kind
        {
        case PictureHevc:  .hevc.seekTo(rank)
        case PictureMpeg2: .mpeg2.seekTo(rank)
        default: .avc.seekTo(rank)
        }
    }

    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        switch .kind
        {
        case PictureHevc:  try .hevc.decodeNext(source, target)
        case PictureMpeg2: try .mpeg2.decodeNext(source, target)
        default: try .avc.decodeNext(source, target)
        }
    }

    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        switch .kind
        {
        case PictureHevc:  try .hevc.decodeNextPlanes(source, target)
        case PictureMpeg2: try .mpeg2.decodeNextPlanes(source, target)
        default: try .avc.decodeNextPlanes(source, target)
        }
    }
}
