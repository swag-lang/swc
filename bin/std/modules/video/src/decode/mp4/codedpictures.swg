#global namespace Mp4

using Core, Pixel

// The coded track of an ISO-BMFF video. Its sample entries select AVC or HEVC.
#[Swag.NoCopy]
internal struct CodedPictures
{
    avc:                H264.AvcStream
    hevc:               Hevc.HevcStream
    isHevc:             bool
    sampleAspectWidth:  u32 = 1
    sampleAspectHeight: u32 = 1
}

impl CodedPictures
{
    mtd open(isHevc: bool, config: [..] const u8, frames: #move Array!{SampleEntry}) fail
    {
        .isHevc = isHevc
        if isHevc
        {
            try .hevc.open(config, #move frames)
            .sampleAspectWidth  = .hevc.sampleAspectWidth
            .sampleAspectHeight = .hevc.sampleAspectHeight
        }
        else
        {
            try .avc.open(config, #move frames)
            .sampleAspectWidth  = .avc.sampleAspectWidth
            .sampleAspectHeight = .avc.sampleAspectHeight
        }
    }

    mtd const width()->s32  => .isHevc ? .hevc.width : .avc.width
    mtd const height()->s32 => .isHevc ? .hevc.height : .avc.height

    mtd const displaySize(width, height: s32, aspectWidth, aspectHeight: u32)->{width, height: s32}
    {
        let ratioWidth  = aspectWidth ? aspectWidth : .sampleAspectWidth
        let ratioHeight = aspectHeight ? aspectHeight : .sampleAspectHeight
        return pictureDisplaySize(width, height, ratioWidth, ratioHeight)
    }

    mtd const syncRankAt(rank: u64)->u64 =>
        .isHevc ? .hevc.syncRankAt(rank) : .avc.syncRankAt(rank)

    mtd const sampleIndexAtRank(rank: u64)->u32 =>
        .isHevc ? .hevc.sampleAtRank[rank] : .avc.sampleAtRank[rank]

    mtd seekTo(rank: u64)
    {
        if .isHevc
        {
            .hevc.seekTo(rank)
        }
        else
        {
            .avc.seekTo(rank)
        }
    }

    mtd decodeNext(source: *ByteSource, target: *Image) fail
    {
        if .isHevc
        {
            try .hevc.decodeNext(source, target)
        }
        else
        {
            try .avc.decodeNext(source, target)
        }
    }

    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail
    {
        if .isHevc
        {
            try .hevc.decodeNextPlanes(source, target)
        }
        else
        {
            try .avc.decodeNextPlanes(source, target)
        }
    }
}
