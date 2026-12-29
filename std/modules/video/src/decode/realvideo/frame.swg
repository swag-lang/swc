#global namespace RealVideo
#global internal
#global #[Swag.StrictSafety]

using Core

struct Motion
{
    x: s32
    y: s32
}

struct Macroblock
{
    kind:    s32
    quant:   s32
    cbp:     u32
    deblock: u32
    motion:  [2][4] Motion
}

struct Plane
{
    pixels: Array!{u8}
    width:  s32
    height: s32
    stride: s32
}

impl Plane
{
    mtd resize(width, height: s32)
        where ends .pixels
    {
        .width  = width
        .height = height
        .stride = cast(s32, spreadStride(cast(u64, (((width + 15) & ~15) + 64))))
        .pixels.resize(cast(u64, .stride) * cast(u64, (((height + 15) & ~15) + 64)))
        Slice.fill(.pixels.toSlice(), 128_u8)
    }

    // Where the sample at `x`, `y` stands in `pixels`.
    #[Swag.Inline]
    mtd const offset(x, y: s32)->u64 => cast(u64, (y + 32) * .stride + x + 32)

    #[Swag.Inline]
    mtd const referenceRow(y: s32)->[..] const u8
        where result from .pixels
    {
        let row = Math.clamp(y, 0, .height - 1)
        return .pixels.toSlice()[cast(u64, (row + 32) * .stride + 32) to]
    }
}

struct Frame
{
    planes:    [3] Plane
    blocks:    Array!{Macroblock}
    columns:   s32
    rows:      s32
    timestamp: s32
    valid:     bool
}

impl Frame
{
    mtd resize(width, height: s32)
        where ends .blocks
        where ends .planes
    {
        .valid = false
        .planes[0].resize(width, height)
        .planes[1].resize((width + 1) / 2, (height + 1) / 2)
        .planes[2].resize((width + 1) / 2, (height + 1) / 2)
        .columns = (width + 15) / 16
        .rows    = (height + 15) / 16
        .blocks.clear()
        .blocks.resize(cast(u64, (.columns * .rows)))
    }

    mtd write(target: *PlanarFrame)
        where ends target
    {
        target.resize(.planes[0].width, .planes[0].height)
        target.studioRange = true
        target.matrix      = .Bt601
        target.color       = {}
        for channel in 3_u32
        {
            let plane  = ref .planes[channel]
            let output = channel == 0 ? target.luma.toSlice() : (channel == 1 ? target.chromaB.toSlice() : target.chromaR.toSlice())
            let width  = cast(u64, plane.width)
            for row in plane.height
            {
                let start = cast(u64, row) * width
                let from  = plane.offset(0, cast(s32, row))
                Slice.copy(output[start until start + width], plane.pixels.toSlice()[from until from + width])
            }
        }
    }
}
