//! Format: H.264 scene-cut detection.
//! Supported: NV12 pictures compared with the one before at an eighth of their size.
//! Not supported: Fades and dissolves, whose pictures still resemble the one before.
//! Role: This file tells the recording path which pictures share nothing with their reference.
//
#global #[Swag.StrictSafety]
#global namespace H264
#global internal

using Core, Core.Math

// Luma samples one reduced sample averages, in each direction.
const SceneScale = 8_u64

// Reduced samples along one side of a compared block.
const SceneBlock = 8_u64

// Reduced samples a block may have moved: what the encoder's own motion search reaches.
const SceneReach = 8_s32

// Recognizes the pictures nothing in the previous one predicts.
//
// A cut costs as many bits as a key picture whatever it is coded as, and everything after it
// is predicted from it: starting a new group there buys a finer picture and a clean point.
struct SceneCutDetector
{
    current:  Array!{u8}     // Reduced luma of the picture under test.
    previous: Array!{u8}
    width:    u64
    height:   u64
    apart:    bool     // The previous picture already looked like a cut.
}

impl SceneCutDetector
{
    // Compares a picture with the one passed before it and returns whether a new scene starts.
    // The first picture, and any of another size, has nothing to be compared with.
    mtd isCut(frame: *const Nv12Frame)->bool
        where ends .current
        where .current apart from frame
        where ends .previous
        where .previous apart from frame
    {
        let width      = cast(u64, frame.width) / SceneScale
        let height     = cast(u64, frame.height) / SceneScale
        let comparable = width == .width and height == .height and .current.count != 0
        .width  = width
        .height = height
        Core.swap(ref .current, ref .previous)
        .current.resize(width * height)
        .reduce(frame)
        if not comparable
        {
            .apart = false
            return false
        }

        // Noise and strobes leave every picture unlike the last. Only the first one starts
        // something new; the others are how the scene looks.
        let wasApart = .apart
        .apart = .isApart()
        return .apart and not wasApart
    }

    private mtd reduce(frame: *const Nv12Frame)
    {
        let stride = cast(u64, frame.width)
        let luma   = frame.luma()
        var zero: Simd.U8x16
        for y in .height
        {
            let out = .current.toSlice()[y * .width until (y + 1) * .width]
            for pair in .width / 2
            {
                // The distance to zero is the sum of eight samples in each half.
                var sums: Simd.U64x2
                for row in SceneScale
                {
                    let offset = (y * SceneScale + row) * stride + pair * 16
                    sums += Swag.vecSumAbsDiff(Core.Slice.loadAt!{Simd.U8x16}(luma, offset), zero)
                }

                out[pair * 2]     = cast(u8, (sums[0] + 32) >> 6)
                out[pair * 2 + 1] = cast(u8, (sums[1] + 32) >> 6)
            }

            if .width & 1
            {
                var sum = 32_u32
                for row in SceneScale
                {
                    for column in SceneScale
                    {
                        sum += luma[(y * SceneScale + row) * stride + (.width - 1) * SceneScale + column]
                    }
                }

                out[.width - 1] = cast(u8, sum >> 6)
            }
        }
    }

    // Returns whether the blocks of the picture are closer to their own neighbourhood than to
    // anything around them in the previous picture.
    private mtd const isApart()->bool
    {
        let columns = .width / SceneBlock
        let rows    = .height / SceneBlock
        var inter   = 0_u64
        var intra   = 0_u64
        let samples = .current.toSlice()
        let span    = (SceneBlock - 1) * .width + SceneBlock
        for row in rows
        {
            for column in columns
            {
                let x      = column * SceneBlock
                let y      = row * SceneBlock
                let start  = y * .width + x
                let block  = samples[start until start + span]
                let within = .flatDistance(block)
                intra += within
                inter += .movedDistance(block, cast(s32, x), cast(s32, y), within)
            }
        }

        // Moving, scrolling and noisy pictures stay under six tenths of their own detail, and
        // unrelated ones above eight: a search always finds something a little alike. Pictures
        // almost without detail resemble each other whatever they show.
        let blocks = columns * rows
        return blocks != 0 and intra > blocks * SceneBlock * SceneBlock and inter * 4 > intra * 3
    }

    // Returns the distance of a block to its own average.
    private mtd const flatDistance(block: [..] const u8)->u32
    {
        var sum = 32_u32
        for row in SceneBlock
        {
            for column in SceneBlock
            {
                sum += block[row * .width + column]
            }
        }

        let mean   = Simd.splat(cast(u8, sum >> 6))
        var result = 0_u32
        for row in SceneBlock / 2
        {
            result += Simd.sumAbsoluteDifferences(loadLossyPair(block, row * 2 * .width, (row * 2 + 1) * .width), mean)
        }

        return result
    }

    // Returns the distance of a block to the closest one within reach in the previous picture, or
    // `bound` when none comes closer. A block already matched in place is not searched.
    private mtd const movedDistance(block: [..] const u8, x, y: s32, bound: u32)->u32
    {
        let source = .previous.toSlice()
        let start  = cast(u64, y) * .width + cast(u64, x)
        var best   = lossySad8Below(block, .width, source[start until start + block.count], .width, SceneBlock, bound)
        if best * 4 <= bound
        {
            return best
        }

        let right  = cast(s32, .width - SceneBlock)
        let bottom = cast(s32, .height - SceneBlock)
        for dy in Math.max(-SceneReach, -y) to Math.min(SceneReach, bottom - y)
        {
            for dx in Math.max(-SceneReach, -x) to Math.min(SceneReach, right - x)
            {
                let offset = cast(u64, y + dy) * .width + cast(u64, x + dx)
                best = lossySad8Below(block, .width, source[offset until offset + block.count], .width, SceneBlock, best)
            }
        }

        return best
    }
}
