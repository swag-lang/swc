//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns macroblock syntax, residuals, motion data, and reconstruction scheduling.
//
#global namespace H264
#global internal

using Core, Core.Errors, Core.Math

// The macroblock layer, sections 7.3.5 and 8.4: one entropy-independent parsed form, the
// motion derivations that fill it, and the slice decoding loop.

// Coded 4x4 block order to raster order inside a macroblock.
const CodedToRaster4: [16] u8 = [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15]

// Inter partition shapes of a macroblock.
const Shape16x16 = 0_u8
const Shape16x8  = 1_u8
const Shape8x16  = 2_u8
const Shape8x8   = 3_u8

// Sub-partition shapes of one 8x8 quadrant.
const Sub8x8 = 0_u8
const Sub8x4 = 1_u8
const Sub4x8 = 2_u8
const Sub4x4 = 3_u8

// Geometry of one inter partition, in 4x4 block units.
struct PartGeom
{
    x4:   s32
    y4:   s32
    w4:   s32
    h4:   s32
    hint: u32     // Directional prediction shortcut: 0 none, 1/2 top/bottom 16x8, 3/4 left/right 8x16.
}

// One motion-compensation region with its final motion.
struct McJob
{
    x, y:   s32     // Luma offset inside the macroblock.
    width:  s32
    height: s32
    refIdx: [2] s8
    mv:     [2, 2] s16
}

// Extra motion regions are cold for the overwhelmingly common one-job macroblock.
struct MbExtraJobs
{
    jobs: [15] McJob
}

// Coefficients live outside the hot macroblock record. Inter skip macroblocks never touch this
// storage, while coded macroblocks index the matching entry in Decoder.parsedResiduals.
//
// A DC block keeps its levels in scan order, as they go through a transform of their own
// first. Every other block holds its coefficients dequantized and in raster order, so the
// inverse transform reads it in place.
struct MbResidual!{C}
{
    lumaDc:     [16] C
    lumaCoeffs: [256] C     // Sixteen per 4x4 block or sixty-four per 8x8 quadrant.
    chromaDc:   [8] C       // Four per plane.
    chromaAc:   [128] C     // Sixteen per chroma block; the DC joins at reconstruction.
}

// An identity multiplier for the shift used by each entropy coefficient store.
private const BypassScale4: [16] u32 = [
    16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 16]
private const BypassScale8: [64] u32 = [
    64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64,
    64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64,
    64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64,
    64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64, 64]

// The coefficients of the two colour planes of a 4:2:2 macroblock.
struct MbResidual422!{C}
{
    dc: [16] C      // Eight DC coefficients per plane.
    ac: [256] C     // Eight 4x4 blocks per plane.
}

// The coefficients of the two colour planes of a 4:4:4 macroblock.
//
// A 4:4:4 colour plane is coded exactly as luma is, so it needs the whole of a luma plane's
// storage rather than the four small chroma blocks of a 4:2:0 macroblock. It lives apart from
// [[Video.H264.MbResidual]] because a 4:2:0 stream, which is nearly every stream, would
// otherwise pay for it at every macroblock of every picture.
struct MbResidual444!{C}
{
    dc: [32] C      // Sixteen Intra_16x16 DC coefficients per plane.
    ac: [512] C     // Sixteen coefficients per raster 4x4 block, per plane.
    t8: [512] C     // Sixty-four coefficients per 8x8 quadrant, per plane.
}

// The coefficients of one macroblock whose samples have more than eight bits.
struct DeepResidual
{
    luma:   MbResidual!{s32}
    planes: MbResidual444!{s32}
}

// Where one colour plane of a macroblock keeps what it needs to be parsed and reconstructed.
//
// Luma answers with its own arrays and a 4:4:4 colour plane with the matching part of
// [[Video.H264.MbResidual444]], which is the whole of the difference between them: everything
// downstream of this takes the plane's storage and runs the same code.
struct PlaneResidual!{C}
{
    // Luma borrows the same coefficients for the two mutually exclusive transform sizes.
    dc: [*] C      // Sixteen Intra_16x16 DC coefficients.
    ac: [*] C      // Sixteen coefficients per raster 4x4 block.
    t8: [*] C      // Sixty-four coefficients per 8x8 quadrant.
    nz: [*] u8     // Nonzero counts per raster 4x4 block, with the CAVLC count semantics.
}

// One parsed macroblock, whatever the entropy coding. Its frequently scanned control and motion
// state remains compact; the large residual payload is cold for skipped inter macroblocks.
struct Mb
{
    mbX, mbY:     s32     // Position in the picture it is reconstructed into.
    sliceIndex:   u32     // Reconstruction context in Decoder.pictureSlices.
    structure:    u8      // In an adaptive frame, what a macroblock covers, as `Frame.structure`.
    intraEdges:   u8      // In an adaptive frame, the edges intra prediction can read.
    class:        u8
    skipped:      bool
    transform8x8: bool
    directMb:     bool     // B_Direct_16x16.
    i16Mode:      u32
    chromaMode:   u32
    intraModes:   [16] u8     // Per raster 4x4 block.
    shape:        u8
    subShape:     [4] u8
    subType:      [4] u8     // Raw B sub-macroblock type, for its list usage.
    subDirect:    [4] bool
    ctxRef:       [2, 4] s8     // Parsed reference per quadrant, for the CABAC contexts.
    refIdx:       [2, 4] s8     // Per 8x8 quadrant; -1 when the list is unused.
    decodedMask:  u32           // Raster 4x4 blocks already reconstructed, for intra prediction.
    motionMask:   [2] u32       // Raster 4x4 blocks whose motion is assigned, per reference list.
    firstJob:     McJob
    extraJobs:    maybe *MbExtraJobs
    jobCount:     u32
    cbpLuma:      u32
    cbpChroma:    u32
    qp:           s32

    // The coefficients: 16-bit ones, or 32-bit ones when samples have more than eight bits.
    residual:      maybe *void     // A `MbResidual`.
    extraResidual: maybe *void     // The colour plane storage of a 4:2:2 or 4:4:4 macroblock.

    // Nonzero bookkeeping, CAVLC count semantics.
    nzLuma: [16] u8     // Per raster 4x4 block.

    // Per chroma block: four of them in 4:2:0, and the sixteen raster 4x4 blocks of the plane
    // in 4:4:4, where a colour plane carries as many blocks as luma.
    nzCb:        [16] u8
    nzCr:        [16] u8
    dcFlags:     [3] u8
    codedBlocks: [16] u8     // Any coefficient in the block, for deblocking.
}

impl Mb
{
    // Returns the luma and 4:2:0 chroma coefficients of the macroblock.
    #[Swag.Inline]
    mtd const coefficients!{C}()->*MbResidual!{C} => cast(*MbResidual!{C}, unwrap .residual)
}

// One neighbor's motion state, as the motion vector prediction reads it. The differences and
// the direct flag the CABAC contexts need are read by `neighborMvd` and `refCtxFlag`.
struct NeighborMotion
{
    available: bool
    intra:     bool
    refIdx:    s8
    mvX:       s16
    mvY:       s16
}

// What spatial direct prediction takes from the neighbors of a macroblock.
struct DirectSpatial
{
    refIdx: [2] s32
    mv0:    [2] s16
    mv1:    [2] s16
    zero:   bool     // No neighbor has a reference: both lists use their first one, without motion.
}

// One macroblock next to the one being parsed: whether this slice decoded it, its summary, and
// where its blocks sit on the picture grids.
struct MbNeighbor
{
    available:  bool
    info:       maybe *MbInfo     // Null when unavailable.
    mbIndex:    u64
    blockBase:  u64     // Grid index of its top-left 4x4 block.
    chromaBase: u64     // Chroma grid index of its top-left chroma block.
}

// The macroblocks around the one being parsed, resolved once per macroblock.
//
// Every question a macroblock asks of its surroundings — a motion vector, a nonzero count, an
// intra mode, a context flag — used to re-derive this from absolute block coordinates: bounds,
// macroblock index, slice membership, class. Some three hundred thousand questions a picture
// concern the same four macroblocks, so they are answered from here with a block offset.
struct MbNeighbors
{
    a, b, c, d: MbNeighbor     // Left, top, top-right, top-left.
    mbIndex:    u64            // Index of the current macroblock's own records.
    blockBase:  u64            // Grid index of the current macroblock's top-left 4x4 block.
    chromaBase: u64            // Chroma grid index of its top-left chroma block.

    // Beside a pair of the other kind the rows left of a block do not follow each other, so the
    // blocks above and to the left of the ones at the left edge are resolved on their own.
    splitLeft: bool
    e:         MbNeighbor
}

impl Slice
{
    // Resolves the macroblocks around the one at the current address, once per macroblock.
    //
    // The four answers are written in place from one read of the picture geometry, rather than
    // four calls that each reload it and return a record to copy.
    mtd resolveNeighbors()
    {
        let dec       = unwrap .dec
        let mbWidth   = dec.sps!.mbWidth
        let mbInfo    = dec.mbInfo.storage()
        let mbX       = .mbX
        let mbY       = .mbY
        let sliceId   = .sliceId
        let index     = cast(u64, (mbY * mbWidth + mbX))
        let block     = cast(u64, mbY * 4) * dec.gridPitch + cast(u64, mbX * 4)
        let row       = cast(u64, mbWidth)
        let chromaRow = cast(u64, dec.sps.chromaBlockRows()) * row * 2
        let chroma    = cast(u64, mbY) * chromaRow + cast(u64, mbX * 2)
        .neighbors.mbIndex    = index
        .neighbors.blockBase  = block
        .neighbors.chromaBase = chroma

        // An unavailable neighbor's indexes wrap below zero and are never read.
        fillNeighbor(ref .neighbors.a, mbX > 0, mbInfo, sliceId, index - #wrap 1, block - #wrap 4, chroma - #wrap 2)
        fillNeighbor(ref .neighbors.b, mbY > 0, mbInfo, sliceId, index - #wrap row, block - #wrap row * 16, chroma - #wrap chromaRow)
        fillNeighbor(ref .neighbors.c, mbY > 0 and mbX + 1 < mbWidth, mbInfo, sliceId, index - #wrap row + #wrap 1, block - #wrap row * 16 + #wrap 4, chroma - #wrap chromaRow + #wrap 2)
        fillNeighbor(ref .neighbors.d, mbX > 0 and mbY > 0, mbInfo, sliceId, index - #wrap row - #wrap 1, block - #wrap row * 16 - #wrap 4, chroma - #wrap chromaRow - #wrap 2)
    }

    // Fills one neighbor macroblock, available when it lies in the picture and this slice
    // decoded it; the indexes are those of its macroblock record, its top-left 4x4 block and
    // its top-left chroma block.
    #[Swag.Inline]
    func fillNeighbor(result: *MbNeighbor, inPicture: bool, mbInfo: [*] MbInfo, sliceId: u16, index, block, chroma: u64)
        where result.info keeps mbInfo
    {
        result.available  = false
        result.info       = null
        result.mbIndex    = 0
        result.blockBase  = 0
        result.chromaBase = 0
        if not inPicture
        {
            return
        }

        let info = ref mbInfo[index]
        if info.sliceId != sliceId
        {
            return
        }

        result.available  = true
        result.info       = info
        result.mbIndex    = index
        result.blockBase  = block
        result.chromaBase = chroma
    }

    // Reports whether the macroblock at `mbX`, `mbY` belongs to this slice's decoded region.
    mtd const mbAvailable(mbX, mbY: s32)->bool
    {
        let dec = unwrap .dec
        let sps = unwrap dec.sps
        if mbX < 0 or mbY < 0 or mbX >= sps.mbWidth
        {
            return false
        }

        return dec.mbInfo[cast(u64, (mbY * sps.mbWidth + mbX))].sliceId == .sliceId
    }

    // Returns the macroblock info at a position the caller knows is valid.
    #[Swag.Inline]
    mtd const mbInfoAt(mbX, mbY: s32)->*MbInfo
    {
        let dec = unwrap .dec
        return ref dec.mbInfo[cast(u64, (mbY * dec.sps!.mbWidth + mbX))]
    }

    // Fetches the motion of the 4x4 block at `rx`, `ry` relative to the macroblock's top-left
    // block: `rx` runs from -1 to 4 and `ry` from -1 to 3, so the block lies in the macroblock
    // itself or in one of its four resolved neighbors.
    //
    // A block of the current macroblock is available once its motion is final; a block of
    // another macroblock once that macroblock belongs to the same slice. To the right of the
    // current macroblock nothing is decoded yet.
    mtd const motionAt(mb: *Mb, list: u32, rx, ry: s32)->NeighborMotion
    {
        var result: #returntype
        let dec = unwrap .dec

        var neighbor: maybe *const MbNeighbor
        if ry < 0
        {
            if rx < 0
            {
                neighbor = ref .neighbors.d
            }
            else if rx >= 4
            {
                neighbor = ref .neighbors.c
            }
            else
            {
                neighbor = ref .neighbors.b
            }
        }
        else if rx < 0
        {
            neighbor = ref .neighbors.a
        }
        else if rx >= 4
        {
            return result
        }

        var index: u64
        if neighbor == null
        {
            // A block of the current macroblock contributes as soon as its motion for this
            // list is assigned, which is how earlier partitions feed the entropy contexts
            // and the prediction of later ones.
            if (mb.motionMask[list] & (1_u32 << cast(u32, (ry * 4 + rx)))) == 0
            {
                return result
            }

            index = .neighbors.blockBase + cast(u64, ry) * dec.gridPitch + cast(u64, rx)
        }
        else
        {
            let other = neighbor
            if not other.available
            {
                return result
            }

            let info = unwrap other.info
            if info.class != MbClassInter and not info.composed
            {
                result.available = true
                result.intra     = true
                result.refIdx    = -1
                return result
            }

            if info.compact
            {
                // A P-skip refers to the first picture of list 0 and to nothing in list 1
                // (deriveSkipP), and its vector is in the compact lanes it published for the
                // filter, sixteen bytes a macroblock, rather than in its whole parsed record,
                // which the macroblock above has long left the cache with.
                let lanes = cast([*] const s16, (dec.skipMotion.storage() + other.mbIndex))
                result.available = true
                result.refIdx    = list == 0 ? 0 : -1
                result.mvX       = list == 0 ? lanes[0] : 0
                result.mvY       = list == 0 ? lanes[1] : 0
                return result
            }

            index = other.blockBase + cast(u64, ry & 3) * dec.gridPitch + cast(u64, rx & 3)
        }

        index &= dec.motionContextMask
        let motion = list == 0 ? ref dec.motionL0[index] : ref dec.motionL1[index]
        result.available = true
        result.refIdx    = motion.refIdx
        result.mvX       = motion.mvX
        result.mvY       = motion.mvY
        return result
    }

    // Returns the motion vector difference of the block left of (`rx` = -1) or above (`ry` = -1)
    // a block of the current macroblock, as [[motionAt]] reports it: zero for a block with no
    // coded motion of this list. The CABAC contexts of a difference read nothing else, so they
    // skip the record the prediction needs.
    mtd const neighborMvd(mb: *Mb, list: u32, rx, ry: s32)->[2] s16
    {
        var result: #returntype
        let dec = unwrap .dec
        var index:  u64
        if rx >= 0 and ry >= 0
        {
            if (mb.motionMask[list] & (1_u32 << cast(u32, (ry * 4 + rx)))) == 0
            {
                return result
            }

            index = .neighbors.blockBase + cast(u64, ry) * dec.gridPitch + cast(u64, rx)
        }
        else
        {
            let other = rx < 0 ? ref .neighbors.a : ref .neighbors.b
            if not other.available
            {
                return result
            }

            let info = unwrap other.info
            if (info.class != MbClassInter and not info.composed) or info.compact
            {
                return result
            }

            index = other.blockBase + cast(u64, ry & 3) * dec.gridPitch + cast(u64, rx & 3)
        }

        let diffs = list == 0 ? dec.mvdL0.storage() : dec.mvdL1.storage()
        index     &= dec.motionContextMask
        result[0] = diffs[index * 2]
        result[1] = diffs[index * 2 + 1]
        return result
    }

    // Median motion-vector prediction for one partition, section 8.4.1.3.
    //
    // `x4`, `y4` are macroblock-relative block coordinates, `w4`, `h4` the partition size in
    // blocks. `shapeHint` carries the 16x8/8x16 directional shortcuts: 0 none, 1 top 16x8,
    // 2 bottom 16x8, 3 left 8x16, 4 right 8x16.
    mtd predictMv(mb: *Mb, list: u32, x4, y4, w4: s32, refIdx: s32, shapeHint: u32)->[2] s16
    {
        let a = .motionAt(mb, list, x4 - 1, y4)
        let b = .motionAt(mb, list, x4, y4 - 1)
        var c = .motionAt(mb, list, x4 + w4, y4 - 1)
        if not c.available
        {
            if .neighbors.splitLeft and x4 == 0 and y4 > 0
            {
                c = .splitLeftMotion(list, y4 - 1)
            }
            else
            {
                c = .motionAt(mb, list, x4 - 1, y4 - 1)
            }
        }

        // Directional shortcuts for the two-partition shapes.
        switch shapeHint
        {
        case 1:
            if b.available and not b.intra and cast(s32, b.refIdx) == refIdx
            {
                return [b.mvX, b.mvY]
            }

        case 2:
            if a.available and not a.intra and cast(s32, a.refIdx) == refIdx
            {
                return [a.mvX, a.mvY]
            }

        case 3:
            if a.available and not a.intra and cast(s32, a.refIdx) == refIdx
            {
                return [a.mvX, a.mvY]
            }

        case 4:
            if c.available and not c.intra and cast(s32, c.refIdx) == refIdx
            {
                return [c.mvX, c.mvY]
            }

        default:
            break
        }

        // With only the left neighbor to go by, its motion is the prediction.
        if a.available and not b.available and not c.available
        {
            return [a.mvX, a.mvY]
        }

        // A single neighbor sharing the reference wins over the median.
        let matchA = a.available and not a.intra and cast(s32, a.refIdx) == refIdx
        let matchB = b.available and not b.intra and cast(s32, b.refIdx) == refIdx
        let matchC = c.available and not c.intra and cast(s32, c.refIdx) == refIdx
        if matchA and not matchB and not matchC
        {
            return [a.mvX, a.mvY]
        }

        if matchB and not matchA and not matchC
        {
            return [b.mvX, b.mvY]
        }

        if matchC and not matchA and not matchB
        {
            return [c.mvX, c.mvY]
        }

        return [Math.median(a.mvX, b.mvX, c.mvX), Math.median(a.mvY, b.mvY, c.mvY)]
    }

    // Stores the final motion of one partition into the picture grid and the parse state.
    //
    // As FFmpeg's `fill_rectangle` does, a block's record goes out as one eight-byte word and its
    // difference pair as one four-byte word, row after row from a pointer, and a whole row of four
    // direct flags as one word.
    mtd assignMotion(mb: *Mb, list: u32, x4, y4, w4, h4: s32, refIdx: s32, mv: [2] s16, mvd: [2] s16, isDirect: bool)
    {
        let dec   = unwrap .dec
        let gw    = dec.gridPitch
        let refId = refIdx >= 0 ? .activeRef(list, refIdx).identity : NoReferenceIdentity
        let entry = packedMotion(mv, cast(s8, refIdx), refId)
        let diff  = cast(u32, cast #bit (u16, mvd[0])) | (cast(u32, cast #bit (u16, mvd[1])) << 16)
        let flag  = isDirect ? 1_u8 : 0_u8
        let grid  = cast([*] u64, (list == 0 ? dec.motionL0.storage() : dec.motionL1.storage()))
        let diffs = cast([*] u32, (list == 0 ? dec.mvdL0.storage() : dec.mvdL1.storage()))
        let flags = dec.directFlags.storage()
        let width = cast(u64, w4)
        var index = .neighbors.blockBase + cast(u64, y4) * gw + cast(u64, x4)
        if width == 4
        {
            // A full row is two stores of a record pair and one of four difference pairs.
            let pair = Simd.splat(entry)
            let quad = Simd.splat(diff)
            for _ in cast(u64, h4)
            {
                let context = index & dec.motionContextMask
                Simd.store(grid + context, pair)
                Simd.store(grid + context + 2, pair)
                Simd.store(diffs + context, quad)
                cast([*] u32, (flags + context))[0] = cast(u32, flag) * 0x01010101
                index += gw
            }
        }
        else if width == 2
        {
            let pair  = Simd.splat(entry)
            let twice = cast(u64, diff) | (cast(u64, diff) << 32)
            for _ in cast(u64, h4)
            {
                let context = index & dec.motionContextMask
                Simd.store(grid + context, pair)
                cast([*] u64, (diffs + context))[0] = twice
                cast([*] u16, (flags + context))[0] = cast(u16, flag) * 0x0101
                index += gw
            }
        }
        else
        {
            for _ in cast(u64, h4)
            {
                let context = index & dec.motionContextMask
                for column in width
                {
                    grid[context + column]  = entry
                    diffs[context + column] = diff
                    flags[context + column] = flag
                }

                index += gw
            }
        }

        let rowMask = ((1_u32 << cast(u32, w4)) - 1) << cast(u32, x4)
        for row in cast(u32, h4)
        {
            let mask = rowMask << cast(u32, ((y4 + cast(s32, row)) * 4))
            mb.motionMask[list] |= mask
        }
    }

    // Publishes both reference lists of a skip or direct region in one grid pass. These modes
    // carry zero motion-vector differences, and writing the shared direct flag once avoids the
    // duplicate store made by two independent list assignments.
    mtd assignSkipMotion(mb: *Mb, x4, y4, w4, h4: s32, refIdx: [2] s8, mv0, mv1: [2] s16, isDirect: bool)
    {
        let dec    = unwrap .dec
        let gw     = dec.gridPitch
        let id0    = refIdx[0] >= 0 ? .activeRef(0, cast(u64, refIdx[0])).identity : NoReferenceIdentity
        let id1    = refIdx[1] >= 0 ? .activeRef(1, cast(u64, refIdx[1])).identity : NoReferenceIdentity
        let entry0 = BlockMotion{mvX: mv0[0], mvY: mv0[1], refIdx: refIdx[0], refId: id0}
        let entry1 = BlockMotion{mvX: mv1[0], mvY: mv1[1], refIdx: refIdx[1], refId: id1}
        if x4 == 0 and y4 == 0 and w4 == 4 and h4 == 4
        {
            // One block record is eight bytes, so one store publishes two blocks and two cover
            // a whole macroblock row of the grid. The record is packed in a scalar register and
            // broadcast: a vector assembled lane by lane goes through memory and its wide load
            // waits on the narrow stores.
            let pair0   = Simd.splat(packedMotion(mv0, refIdx[0], id0))
            let pair1   = Simd.splat(packedMotion(mv1, refIdx[1], id1))
            let zeros16 = Simd.splat(0_s16)
            let direct  = Simd.splat(isDirect ? 1_u8 : 0)
            for row in 4_u64
            {
                let index   = .neighbors.blockBase + row * gw
                let context = index & dec.motionContextMask
                let grid0   = cast([*] u64, (dec.motionL0.storage() + context))
                let grid1   = cast([*] u64, (dec.motionL1.storage() + context))
                Simd.store(grid0, pair0)
                Simd.store(grid0 + 2, pair0)
                Simd.store(grid1, pair1)
                Simd.store(grid1 + 2, pair1)
                Simd.store(dec.mvdL0.storage() + context * 2, zeros16)
                Simd.store(dec.mvdL1.storage() + context * 2, zeros16)
                Simd.storeLow4(dec.directFlags.storage() + context, direct)
            }

            mb.motionMask[0] |= 0xFFFF
            mb.motionMask[1] |= 0xFFFF
            return
        }

        for row in cast(u64, h4)
        {
            for column in cast(u64, w4)
            {
                let index   = .neighbors.blockBase + (cast(u64, y4) + row) * gw + cast(u64, x4) + column
                let context = index & dec.motionContextMask
                dec.motionL0[context]      = entry0
                dec.motionL1[context]      = entry1
                dec.mvdL0[context * 2]     = 0
                dec.mvdL0[context * 2 + 1] = 0
                dec.mvdL1[context * 2]     = 0
                dec.mvdL1[context * 2 + 1] = 0
                dec.directFlags[context]   = isDirect ? 1 : 0
            }
        }

        let rowMask = ((1_u32 << cast(u32, w4)) - 1) << cast(u32, x4)
        for row in cast(u32, h4)
        {
            let mask = rowMask << cast(u32, ((y4 + cast(s32, row)) * 4))
            mb.motionMask[0] |= mask
            mb.motionMask[1] |= mask
        }
    }

    // Adds one motion-compensation job.
    mtd addJob(mb: *Mb, x4, y4, w4, h4: s32, refIdx: [2] s8, mv0, mv1: [2] s16)
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let job = .jobAt(mb, mb.jobCount)
        job.x        = x4 * 4
        job.y        = y4 * 4
        job.width    = w4 * 4
        job.height   = h4 * 4
        job.refIdx   = refIdx
        job.mv[0, 0] = mv0[0]
        job.mv[0, 1] = mv0[1]
        job.mv[1, 0] = mv1[0]
        job.mv[1, 1] = mv1[1]
        mb.jobCount  += 1
    }

    // Returns one motion region, keeping the common first region in the hot macroblock record.
    mtd jobAt(mb: *Mb, index: u32)->*McJob
        where result from me or mb
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        if index == 0
        {
            return ref mb.firstJob
        }

        if not mb.extraJobs
        {
            let dec = unwrap .dec
            if dec.inlineRecon
            {
                mb.extraJobs = ref .scratchExtraJobs
            }
            else
            {
                let entry = dec.parsedExtraJobs.count
                dec.parsedExtraJobs.resize(entry + 1)
                mb.extraJobs = ref dec.parsedExtraJobs[entry]
            }
        }

        return ref mb.extraJobs.jobs[index - 1]
    }

    // Derives the motion of a P-skip macroblock, section 8.4.1.1.
    mtd deriveSkipP(mb: *Mb)
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let a     = .motionAt(mb, 0, -1, 0)
        let b     = .motionAt(mb, 0, 0, -1)
        var mv: [2] s16
        let zeroA = a.available and not a.intra and a.refIdx == 0 and a.mvX == 0 and a.mvY == 0
        let zeroB = b.available and not b.intra and b.refIdx == 0 and b.mvX == 0 and b.mvY == 0
        if a.available and b.available and not zeroA and not zeroB
        {
            mv = .predictMv(mb, 0, 0, 0, 4, 0, 0)
        }

        var zero:  [2] s16
        var noRef: [2] s8 = [0, -1]

        // A P-skip carries one uniform motion region. Neighbor prediction already reads that
        // region from `firstJob`, reconstruction consumes the job directly, and deblocking does
        // the same. Avoid publishing nineteen bytes of redundant 4x4-grid state per block on
        // the overwhelmingly common path of screen recordings.
        mb.motionMask[0] = 0xFFFF
        mb.motionMask[1] = 0xFFFF
        .addJob(mb, 0, 0, 4, 4, noRef, mv, zero)
    }

    // Derives the direct motion of a B macroblock region, section 8.4.1.2.
    //
    // `quad` selects one 8x8 quadrant, or -1 for the whole macroblock.
    mtd deriveDirect(mb: *Mb, quad: s32)
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        if .dec!.interlaced
        {
            .deriveDirectInterlaced(mb, quad)
        }
        else if .header.directSpatial
        {
            .deriveDirectSpatial(mb, quad)
        }
        else
        {
            .deriveDirectTemporal(mb, quad)
        }
    }

    // Returns the co-located 4x4 block index of the first list-1 reference for one block.
    mtd const colBlockIndex(_: *Mb, x4, y4: s32)->u64 => .neighbors.blockBase + cast(u64, y4) * .dec!.gridPitch + cast(u64, x4)

    // Returns the macroblock's index in the picture, which the co-located records are kept by.
    mtd const colMbIndex(_: *Mb)->u64 => .neighbors.mbIndex

    // Predicts the references and vectors every block of a spatial direct region starts from.
    #[Swag.Inline]
    mtd predictDirectSpatial(mb: *Mb)->DirectSpatial
    {
        // One reference pair and one prediction for the whole macroblock.
        var refL0 = -1_s32
        var refL1 = -1_s32
        for list in 2_u32
        {
            let a = .motionAt(mb, list, -1, 0)
            let b = .motionAt(mb, list, 0, -1)
            var c = .motionAt(mb, list, 4, -1)
            if not c.available
            {
                c = .motionAt(mb, list, -1, -1)
            }

            var minimum = -1_s32
            if a.available and not a.intra and a.refIdx >= 0
            {
                minimum = cast(s32, a.refIdx)
            }

            if b.available and
               not b.intra and
               b.refIdx >= 0 and
               (minimum < 0 or cast(s32, b.refIdx) < minimum)
            {
                minimum = cast(s32, b.refIdx)
            }

            if c.available and
               not c.intra and
               c.refIdx >= 0 and
               (minimum < 0 or cast(s32, c.refIdx) < minimum)
            {
                minimum = cast(s32, c.refIdx)
            }

            if list == 0
            {
                refL0 = minimum
            }
            else
            {
                refL1 = minimum
            }
        }

        var mvL0: [2] s16
        var mvL1: [2] s16
        let zeroPred = refL0 < 0 and refL1 < 0
        if zeroPred
        {
            refL0 = 0
            refL1 = 0
        }
        else
        {
            if refL0 >= 0
            {
                mvL0 = .predictMv(mb, 0, 0, 0, 4, refL0, 0)
            }

            if refL1 >= 0
            {
                mvL1 = .predictMv(mb, 1, 0, 0, 4, refL1, 0)
            }
        }

        return {[refL0, refL1], mvL0, mvL1, zeroPred}
    }

    // Spatial direct prediction, section 8.4.1.2.2.
    mtd deriveDirectSpatial(mb: *Mb, quad: s32)
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let dec = unwrap .dec
        let col = unwrap .refs[1, 0].frame

        // A co-located block only stands still for a reference that is short-term now.
        let colIsShort = not .refs[1, 0].isLong

        let prediction = .predictDirectSpatial(mb)
        let refL0      = prediction.refIdx[0]
        let refL1      = prediction.refIdx[1]
        let mvL0       = prediction.mv0
        let mvL1       = prediction.mv1
        let zeroPred   = prediction.zero

        // A whole direct macroblock normally uses the same co-located zero decision in all four
        // quadrants. Publish and compensate it as one 16x16 region instead of constructing four
        // identical 8x8 jobs that reconstruction would merge again later.
        var knownColZeroMask = -1_s32
        if quad < 0 and dec.sps!.direct8x8Inference
        {
            let dependsOnColZero = (refL0 == 0 and (mvL0[0] != 0 or mvL0[1] != 0)) or (refL1 == 0 and (mvL1[0] != 0 or mvL1[1] != 0))
            var uniform          = not dependsOnColZero
            var collapseZero     = false
            if dependsOnColZero
            {
                var mask = 0_u32
                for q in 4_s32
                {
                    let colIndex = .colBlockIndex(mb, (q & 1) * 3, (q >> 1) * 3)
                    let motion   = col.colMotion(.colMbIndex(mb), colIndex)
                    if motion.refIdx == 0 and colIsShort
                    {
                        let cx = cast(s32, motion.mv[0])
                        let cy = cast(s32, motion.mv[1])
                        if cx >= -1 and cx <= 1 and cy >= -1 and cy <= 1
                        {
                            mask |= 1_u32 << cast(u32, q)
                        }
                    }
                }

                knownColZeroMask = cast(s32, mask)
                uniform          = mask == 0 or mask == 15
                collapseZero     = mask == 15
            }

            if uniform
            {
                var blockMvL0 = mvL0
                var blockMvL1 = mvL1
                if refL0 < 0 or (refL0 == 0 and collapseZero)
                {
                    blockMvL0 = [0_s16, 0_s16]
                }

                if refL1 < 0 or (refL1 == 0 and collapseZero)
                {
                    blockMvL1 = [0_s16, 0_s16]
                }

                var refs: [2] s8 = [cast(s8, refL0), cast(s8, refL1)]
                .assignSkipMotion(mb, 0, 0, 4, 4, refs, blockMvL0, blockMvL1, true)
                .addJob(mb, 0, 0, 4, 4, refs, blockMvL0, blockMvL1)
                return
            }
        }

        let quadFirst   = quad < 0 ? 0 : quad
        let quadLast    = quad < 0 ? 3 : quad
        let inference   = dec.sps!.direct8x8Inference
        var currentQuad = quadFirst
        while currentQuad <= quadLast
        {
            let qx = (currentQuad & 1) * 2
            let qy = (currentQuad >> 1) * 2

            // With 8x8 inference every cell of the quadrant reads the same co-located corner,
            // so the whole quadrant derives once and compensates as one job.
            let cellCount = inference ? 1_s32 : 4_s32
            for cell in cellCount
            {
                let bx   = inference ? qx : qx + (cell & 1)
                let by   = inference ? qy : qy + (cell >> 1)
                let span = inference ? 2_s32 : 1_s32

                // The co-located motion decides whether this block collapses to zero.
                var colX = bx
                var colY = by
                if inference
                {
                    colX = (currentQuad & 1) * 3
                    colY = (currentQuad >> 1) * 3
                }

                var colZero = false
                if knownColZeroMask >= 0
                {
                    colZero = (knownColZeroMask & (1 << currentQuad)) != 0
                }
                else
                {
                    let colIndex = .colBlockIndex(mb, colX, colY)
                    let motion   = col.colMotion(.colMbIndex(mb), colIndex)
                    if motion.refIdx == 0 and colIsShort
                    {
                        let cx = cast(s32, motion.mv[0])
                        let cy = cast(s32, motion.mv[1])
                        colZero = cx >= -1 and cx <= 1 and cy >= -1 and cy <= 1
                    }
                }

                var blockMvL0 = mvL0
                var blockMvL1 = mvL1
                if zeroPred
                {
                    blockMvL0 = [0_s16, 0_s16]
                    blockMvL1 = [0_s16, 0_s16]
                }
                else
                {
                    if refL0 == 0 and colZero
                    {
                        blockMvL0 = [0_s16, 0_s16]
                    }

                    if refL1 == 0 and colZero
                    {
                        blockMvL1 = [0_s16, 0_s16]
                    }
                }

                var zeroMv: [2] s16
                if refL0 < 0
                {
                    blockMvL0 = zeroMv
                }

                if refL1 < 0
                {
                    blockMvL1 = zeroMv
                }

                var refs: [2] s8 = [cast(s8, refL0), cast(s8, refL1)]
                .assignSkipMotion(mb, bx, by, span, span, refs, blockMvL0, blockMvL1, true)
                .addJob(mb, bx, by, span, span, refs, blockMvL0, blockMvL1)
            }

            currentQuad += 1
        }
    }

    // Temporal direct prediction, section 8.4.1.2.3.
    mtd deriveDirectTemporal(mb: *Mb, quad: s32)
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let dec        = unwrap .dec
        let col        = unwrap .refs[1, 0].frame
        let currentPoc = dec.currentDecodePoc

        let quadFirst   = quad < 0 ? 0 : quad
        let quadLast    = quad < 0 ? 3 : quad
        let inference   = dec.sps!.direct8x8Inference
        var currentQuad = quadFirst
        while currentQuad <= quadLast
        {
            let qx = (currentQuad & 1) * 2
            let qy = (currentQuad >> 1) * 2

            // With 8x8 inference the whole quadrant shares one co-located corner and one
            // scaled motion, so it derives once and compensates as one job.
            let cellCount = inference ? 1_s32 : 4_s32
            for cell in cellCount
            {
                let bx   = inference ? qx : qx + (cell & 1)
                let by   = inference ? qy : qy + (cell >> 1)
                let span = inference ? 2_s32 : 1_s32

                var colX = bx
                var colY = by
                if inference
                {
                    colX = (currentQuad & 1) * 3
                    colY = (currentQuad >> 1) * 3
                }

                let colIndex = .colBlockIndex(mb, colX, colY)
                let motion   = col.colMotion(.colMbIndex(mb), colIndex)
                var colMvX   = cast(s32, motion.mv[0])
                var colMvY   = cast(s32, motion.mv[1])
                var refL0    = 0_s32
                var longTerm = false
                var poc0     = .refs[0, 0].poc
                if motion.refIdx < 0
                {
                    colMvX = 0
                    colMvY = 0
                }
                else
                {
                    // Map the co-located reference into the current list 0 by picture.
                    let wantedPoc = motion.poc
                    longTerm = not motion.isShort
                    var found = false
                    for index in .refCount[0] where .refs[0, index].poc == wantedPoc
                    {
                        refL0 = cast(s32, index)
                        poc0  = .refs[0, index].poc
                        found = true
                        break
                    }

                    if not found
                    {
                        refL0 = 0
                        poc0  = .refs[0, 0].poc
                    }
                }

                var mvL0: [2] s16
                var mvL1: [2] s16
                let poc1 = .refs[1, 0].poc
                let td   = Math.clamp(poc1 - poc0, -128, 127)
                if longTerm or td == 0 or .refs[0, refL0].isLong
                {
                    mvL0 = [cast(s16, colMvX), cast(s16, colMvY)]
                    mvL1 = [0_s16, 0_s16]
                }
                else
                {
                    let tb    = Math.clamp(currentPoc - poc0, -128, 127)
                    let tx    = (16384 + Math.abs(td / 2)) / td
                    let scale = Math.clamp((tb * tx + 32) >> 6, -1024, 1023)
                    mvL0 = [cast #wrap(s16, ((scale * colMvX + 128) >> 8)), cast #wrap(s16, ((scale * colMvY + 128) >> 8))]
                    mvL1 = [cast #wrap(s16, (cast(s32, mvL0[0]) - colMvX)), cast #wrap(s16, (cast(s32, mvL0[1]) - colMvY))]
                }

                var refs: [2] s8 = [cast(s8, refL0), 0]
                .assignSkipMotion(mb, bx, by, span, span, refs, mvL0, mvL1, true)
                .addJob(mb, bx, by, span, span, refs, mvL0, mvL1)
            }

            currentQuad += 1
        }
    }

    // Decodes every macroblock of the slice. An ordered slice with a known successor
    // is bounded by the first macroblock of that successor.
    #[Swag.Inline]
    mtd decodeData(endMb: u32 = 0) fail
    {
        try .decodeSliceData!{false, false}(endMb)
    }

    #[Swag.Inline]
    mtd decodeDataWithRowProgress(endMb: u32) fail
    {
        try .decodeSliceData!{true, false}(endMb)
    }

    // Decodes the slice of a field, or of a frame that codes no field macroblock.
    mtd decodeInterlacedData() fail
    {
        try .decodeSliceData!{false, true}(0)
    }

    private mtd decodeSliceData!{PublishRows: bool, Interlaced: bool}(endMb: u32) fail
    {
        let dec            = unwrap .dec
        let sps            = unwrap dec.sps
        let pictureMbCount = cast(u32, (sps.mbWidth * (Interlaced ? dec.current!.mbHeight : sps.mbHeight)))
        let mbLimit        = endMb != 0 ? endMb : pictureMbCount
        .activeRefs = cast([*] RefPic, ref .refs[0, 0])
        .mbAddr     = .header.firstMb
        .mbX        = cast(s32, (.mbAddr % cast(u32, sps.mbWidth)))
        .mbY        = cast(s32, (.mbAddr / cast(u32, sps.mbWidth)))
        if .mbAddr >= mbLimit
        {
            fail InvalidFormatError{"H.264 slice starts past the end of the picture"}
        }

        if .isCabac
        {
            .startCabacData()
        }

        let inter = .header.type != SliceTypeI
        let colocated: maybe *Frame = PublishRows and .header.type == SliceTypeB ? .refs[1, 0].frame : null
        var colocatedReadyRows      = colocated ? 0 : Swag.S32.Max
        .publishMetadataRows = PublishRows
        for
        {
            if .mbAddr >= mbLimit
            {
                fail InvalidFormatError{"H.264 slice data runs past the end of the picture"}
            }

            if inter and not .isCabac
            {
                var skipRun = .bits.ue()
                while skipRun > 0
                {
                    if .mbAddr >= mbLimit
                    {
                        fail InvalidFormatError{"H.264 skip run passes the end of the picture"}
                    }

                    try .validateUncoveredMb()
                    #static if PublishRows
                    {
                        if .mbY >= colocatedReadyRows
                        {
                            colocatedReadyRows = try .awaitColocatedMetadata(unwrap colocated)
                        }
                    }

                    #static if Interlaced
                    {
                        .resolvePictureNeighbors()
                    }
                    else
                    {
                        .resolveNeighbors()
                    }

                    try .decodeSkipMb(dec.inlineRecon ? ref .scratchMb : ref dec.parsedMbs[.mbAddr])
                    skipRun -= 1
                }

                if not .bits.moreData()
                {
                    break
                }

                if .mbAddr >= mbLimit
                {
                    fail InvalidFormatError{"H.264 slice data runs past the end of the picture"}
                }
            }

            try .validateUncoveredMb()
            #static if PublishRows
            {
                if .mbY >= colocatedReadyRows
                {
                    colocatedReadyRows = try .awaitColocatedMetadata(unwrap colocated)
                }
            }

            #static if Interlaced
            {
                .resolvePictureNeighbors()
            }
            else
            {
                .resolveNeighbors()
            }

            let mb = dec.inlineRecon ? ref .scratchMb : ref dec.parsedMbs[.mbAddr]
            if inter and .isCabac and .decodeSkipFlagCabac()
            {
                try .decodeSkipMb(mb)
            }
            else
            {
                .prepareMb(mb)
                if .isCabac
                {
                    try .parseMbCabac(mb)
                }
                else
                {
                    try .parseMbCavlc(mb)
                }

                .bookkeepMb(mb)
                if dec.inlineRecon
                {
                    try .reconstructMb(mb)
                    .releaseScratchResidual(mb)
                }

                dec.decodedMbs += 1
                .advanceMb()
            }

            if .isCabac
            {
                if .terminate() != 0
                {
                    break
                }

                if .cabac.hasOverrun()
                {
                    fail InvalidFormatError{"H.264 slice data is truncated"}
                }

                // What the arithmetic layer met and could not decode. It records instead of
                // raising: a bin reader whose caller asks whether the call failed pays an
                // opaque call at every residual block, and a macroblock holds twenty-seven of
                // them. One reading here costs nothing measurable and says the same thing.
                if .cabac.invalid
                {
                    fail InvalidFormatError{"H.264 macroblock syntax does not decode"}
                }
            }
            else if not .bits.moreData()
            {
                break
            }
        }

        if not .isCabac and .bits.overran
        {
            fail InvalidFormatError{"H.264 slice data is truncated"}
        }

        if not PublishRows and dec.inlineRecon and .mbAddr >= pictureMbCount
        {
            dec.completeInlinePicture()
        }
    }

    // Returns an entry of the reference lists the current macroblock uses.
    #[Swag.Inline]
    mtd const activeRef(list, index: u64)->*RefPic => unwrap .activeRefs + list * 32 + index

    // Starts the arithmetic decoder on the slice data, at the next byte boundary.
    mtd startCabacData()
    {
        while .bits.bitPos & 7 != 0
        {
            discard .bits.bit()
        }

        let offset = .bits.bitPos >> 3
        .cabac.initContexts(.qp - .dec!.sps!.qpOffset(), .header.type, .header.cabacInitIdc)
        .cabac.start(.bits.data.buffer + offset, .bits.data.count - offset)
    }

    // Direct prediction reads only the first list-1 reference's current macroblock row.
    private mtd awaitColocatedMetadata(colocated: *Frame)->s32 fail
    {
        let sps   = unwrap .dec!.sps
        let rows  = sps.mbWidth == colocated.mbWidth and sps.mbHeight == colocated.mbHeight ? .mbY + 1 : colocated.progressComplete()
        let ready = colocated.awaitParsedRows(rows)
        if ready == FrameProgressFailed
        {
            fail InvalidFormatError{"H.264 inter block has no reference picture"}
        }

        return ready
    }

    // Reject overlapping slices before they overwrite a macroblock already parsed for this picture.
    private mtd validateUncoveredMb() fail
    {
        if .mbInfoAt(.mbX, .mbY).sliceId != 0
        {
            fail InvalidFormatError{"H.264 picture contains overlapping slices"}
        }
    }

    // Zeroes the coefficients a reconstructed macroblock may have left in the scratch record: its
    // DC blocks, and the blocks of every quadrant and chroma plane its coded block pattern let it
    // parse. Other chroma layouts clear their scratch when they start.
    mtd releaseScratchResidual(mb: *Mb)
    {
        if mb.residual != ref .scratchResidual or mb.extraResidual != null
        {
            return
        }

        let residual = ref .scratchResidual
        if mb.class == MbClassIntra16x16
        {
            Memory.clear(ref residual.lumaDc, #sizeof(residual.lumaDc))
        }

        for quad in 4_u64
        {
            if (mb.cbpLuma & (1_u32 << cast(u32, quad))) == 0
            {
                continue
            }

            if mb.transform8x8
            {
                Memory.clear(ref residual.lumaCoeffs[quad * 64], 64 * #sizeof(s16))
            }
            else
            {
                // The quadrant's two block rows are two pairs of adjacent 4x4 blocks.
                let first = (quad >> 1) * 8 + (quad & 1) * 2
                Memory.clear(ref residual.lumaCoeffs[first * 16], 32 * #sizeof(s16))
                Memory.clear(ref residual.lumaCoeffs[(first + 4) * 16], 32 * #sizeof(s16))
            }
        }

        if mb.cbpChroma != 0
        {
            Memory.clear(ref residual.chromaDc, #sizeof(residual.chromaDc))
        }

        if mb.cbpChroma == 2
        {
            Memory.clear(ref residual.chromaAc, #sizeof(residual.chromaAc))
        }

        .scratchClean = true
    }

    // Resets the parse state for the macroblock at the current address.
    mtd prepareMb(mb: *Mb, clearResiduals: bool = true)
    {
        let dec = unwrap .dec
        mb.mbX           = .mbX
        mb.mbY           = .mbY
        mb.sliceIndex    = cast(u32, .sliceId) - 1
        mb.class         = MbClassInter
        mb.skipped       = false
        mb.transform8x8  = false
        mb.directMb      = false
        mb.decodedMask   = 0
        mb.motionMask[0] = 0
        mb.motionMask[1] = 0
        mb.extraJobs     = null
        mb.jobCount      = 0
        mb.cbpLuma       = 0
        mb.cbpChroma     = 0
        mb.chromaMode    = 0
        mb.i16Mode       = 0
        Memory.clear(ref mb.nzLuma, #sizeof(mb.nzLuma))
        Memory.clear(ref mb.nzCb, #sizeof(mb.nzCb))
        Memory.clear(ref mb.nzCr, #sizeof(mb.nzCr))
        mb.extraResidual = null
        Memory.clear(ref mb.dcFlags, #sizeof(mb.dcFlags))
        Memory.clear(ref mb.codedBlocks, #sizeof(mb.codedBlocks))
        Memory.set(ref mb.refIdx, 0xFF, #sizeof(mb.refIdx))
        Memory.set(ref mb.ctxRef, 0xFF, #sizeof(mb.ctxRef))
        Memory.clear(ref mb.subType, #sizeof(mb.subType))
        Memory.clear(ref mb.subShape, #sizeof(mb.subShape))
        Memory.clear(ref mb.subDirect, #sizeof(mb.subDirect))

        if clearResiduals
        {
            // Full macroblocks can leave uncoded blocks untouched while parsing, and intra
            // reconstruction reads those blocks later. Skipped inter macroblocks have no
            // residual by definition, so their zero bookkeeping keeps these arrays unreachable.
            Memory.set(ref mb.intraModes, cast(u8, IntraDc), #sizeof(mb.intraModes))
            if dec.sps!.bitDepth > 8
            {
                .prepareDeepResidual(mb)
                return
            }

            if dec.inlineRecon
            {
                mb.residual = ref .scratchResidual
            }
            else
            {
                let entry = dec.parsedResiduals.count
                dec.parsedResiduals.resize(entry + 1)
                mb.residual = ref dec.parsedResiduals[entry]
            }

            if mb.residual == ref .scratchResidual and not .scratchClean
            {
                Memory.clear(mb.residual, #sizeof(MbResidual!{s16}))
            }

            .scratchClean = false

            if dec.sps.is444()
            {
                if dec.inlineRecon
                {
                    mb.extraResidual = ref .scratchResidual444
                }
                else
                {
                    let entry = dec.parsedResiduals444.count
                    dec.parsedResiduals444.resize(entry + 1)
                    mb.extraResidual = ref dec.parsedResiduals444[entry]
                }

                Memory.clear(mb.extraResidual, #sizeof(MbResidual444!{s16}))
            }
            else if dec.sps.is422()
            {
                if dec.inlineRecon
                {
                    mb.extraResidual = ref .scratchResidual422
                }
                else
                {
                    let entry = dec.parsedResiduals422.count
                    dec.parsedResiduals422.resize(entry + 1)
                    mb.extraResidual = ref dec.parsedResiduals422[entry]
                }

                Memory.clear(mb.extraResidual, #sizeof(MbResidual422!{s16}))
            }
        }
    }

    // Gives a macroblock of deeper samples cleared storage for the coefficients its format can code.
    private mtd prepareDeepResidual(mb: *Mb)
    {
        let dec    = unwrap .dec
        var record = cast(u64, .sliceId) - 1
        if not dec.inlineRecon
        {
            record = dec.deepResiduals.count
            dec.deepResiduals.resize(record + 1)
        }

        let residual = ref dec.deepResiduals[record]
        mb.residual = ref residual.luma
        Memory.clear(ref residual.luma, #sizeof(residual.luma))
        if dec.sps!.is444() or dec.sps.is422()
        {
            // The planes of a 4:4:4 macroblock need more room than those of a 4:2:2 one.
            mb.extraResidual = ref residual.planes
            Memory.clear(ref residual.planes, #sizeof(residual.planes))
        }
    }

    // Decodes one skipped macroblock.
    mtd decodeSkipMb(mb: *Mb) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let dec = unwrap .dec
        if .header.type == SliceTypeP and not dec.interlaced
        {
            // A P-skip never reads residual, intra, sub-partition, or per-block bookkeeping
            // from the parsed macroblock. Initialize only the compact state its motion,
            // reconstruction, and summary paths consume.
            mb.mbX           = .mbX
            mb.mbY           = .mbY
            mb.sliceIndex    = cast(u32, .sliceId) - 1
            mb.class         = MbClassInter
            mb.skipped       = true
            mb.transform8x8  = false
            mb.directMb      = false
            mb.chromaMode    = 0
            mb.shape         = Shape16x16
            mb.motionMask[0] = 0
            mb.motionMask[1] = 0
            mb.extraJobs     = null
            mb.jobCount      = 0
            mb.cbpLuma       = 0
            mb.cbpChroma     = 0
            mb.qp            = .qp
            .deriveSkipP(mb)
        }
        else
        {
            .prepareMb(mb, clearResiduals: false)
            mb.skipped = true
            mb.shape   = Shape16x16
            mb.qp      = .qp
            if .header.type == SliceTypeB
            {
                .deriveDirect(mb, -1)
            }
            else
            {
                // Neighbors of an interlaced picture read every motion from the grids.
                var zero: [2] s16
                .deriveSkipP(mb)
                .assignSkipMotion(mb, 0, 0, 4, 4, [0_s8, -1], [mb.firstJob.mv[0, 0], mb.firstJob.mv[0, 1]], zero, false)
            }
        }

        .lastQpDelta = 0
        .bookkeepMb(mb)
        if dec.inlineRecon
        {
            try .reconstructMb(mb)
        }

        dec.decodedMbs += 1
        .advanceMb()
    }

    #[Swag.Inline]
    mtd advanceMb()
    {
        if .groupMap
        {
            .advanceInGroup()
            return
        }

        .mbAddr += 1
        .mbX    += 1
        if .mbX == .dec!.sps!.mbWidth
        {
            .mbX = 0
            .mbY += 1
            if .dec.inlineRecon
            {
                if .publishMetadataRows
                {
                    Swag.assert(.dec.decodedMbs == cast(u64, .mbAddr))
                    .dec.current!.publishParsedRows(.mbY)
                }

                .dec.completeReconstructedRow(.mbY - 1)
            }
            else
            {
                .dec.scheduleParsedRows(cast(u32, .mbY))
            }
        }
    }

    // Moves to the next macroblock of the slice group.
    private mtd advanceInGroup()
    {
        let sps     = unwrap .dec!.sps
        let map     = unwrap .groupMap
        let mbCount = cast(u32, (sps.mbWidth * .dec.current!.mbHeight))
        let group   = map[.mbAddr]
        .mbAddr += 1
        while .mbAddr < mbCount and map[.mbAddr] != group
        {
            .mbAddr += 1
        }

        .mbX = cast(s32, .mbAddr) % sps.mbWidth
        .mbY = cast(s32, .mbAddr) / sps.mbWidth
    }

    // Parses one full macroblock with CAVLC entropy coding.
    mtd parseMbCavlc(mb: *Mb) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let dec    = unwrap .dec
        let pps    = unwrap dec.pps
        var mbType = .bits.ue()

        // Fold the slice-type-specific type space onto the intra space.
        var isIntra = false
        if .header.type == SliceTypeI
        {
            isIntra = true
        }
        else if .header.type == SliceTypeP
        {
            if mbType >= 5
            {
                isIntra = true
                mbType  -= 5
            }
        }
        else if mbType >= 23
        {
            isIntra = true
            mbType  -= 23
        }

        if isIntra
        {
            try .parseIntraMb(mb, mbType, fromCabac: false)
        }
        else if .header.type == SliceTypeP
        {
            try .parseInterMbP(mb, mbType)
        }
        else
        {
            try .parseInterMbB(mb, mbType)
        }

        if mb.class == MbClassIPcm
        {
            return
        }

        // Coded block pattern for everything but Intra_16x16.
        if mb.class != MbClassIntra16x16
        {
            let code    = .bits.ue()
            let isIntra = mb.class == MbClassIntra4x4 or mb.class == MbClassIntra8x8

            // A pattern that names no chroma block is a shorter code with a mapping of its own,
            // Table 9-4 stating one column per chroma format.
            if not dec.sps!.hasSubsampledChroma()
            {
                if code >= 16
                {
                    fail InvalidFormatError{"H.264 coded block pattern does not decode"}
                }

                mb.cbpLuma   = cast(u32, (isIntra ? GolombToIntraCbpNoChroma[code] : GolombToInterCbpNoChroma[code]))
                mb.cbpChroma = 0
            }
            else
            {
                if code >= 48
                {
                    fail InvalidFormatError{"H.264 coded block pattern does not decode"}
                }

                let cbp = isIntra ? cast(u32, GolombToIntraCbp[code]) : cast(u32, GolombToInterCbp[code])
                mb.cbpLuma   = cbp & 15
                mb.cbpChroma = cbp >> 4
            }

            // The inter 8x8 transform flag sits after the pattern.
            if mb.cbpLuma != 0 and
               pps.transform8x8 and
               mb.class == MbClassInter and
               not mb.skipped and
               .allowsTransform8x8(mb)
            {
                mb.transform8x8 = .bits.bit() != 0
            }
        }

        if mb.cbpLuma != 0 or mb.cbpChroma != 0 or mb.class == MbClassIntra16x16
        {
            try .applyQpDelta(.bits.se())
        }

        mb.qp = .qp
        if .partitions.isUsed
        {
            try .parsePartitionedResidual(mb)
        }
        else if .dec.sps!.bitDepth > 8
        {
            try .parseResidualCavlc!{s32}(mb)
        }
        else
        {
            try .parseResidualCavlc!{s16}(mb)
        }
    }

    // Parses a residual that lies in another partition than the rest of the macroblock. A macroblock
    // whose partition is missing has none.
    private mtd parsePartitionedResidual(mb: *Mb) fail
    {
        let part = mb.class == MbClassInter ? 1_u64 : 0_u64
        if not .partitions.present[part]
        {
            return
        }

        Core.swap(ref .bits, ref .partitions.bits[part])
        defer Core.swap(ref .bits, ref .partitions.bits[part])
        try .parseResidualCavlc!{s16}(mb)
        if .bits.overran
        {
            fail InvalidFormatError{"H.264 slice data partition is truncated"}
        }
    }

    // Moves the quantizer by what a macroblock states, wrapping over its range, section 7.4.5.
    #[Swag.Inline]
    mtd applyQpDelta(delta: s32) fail
    {
        let count = 52 + .dec!.sps!.qpOffset()
        if delta < -(count / 2) or delta >= count / 2
        {
            fail InvalidFormatError{"H.264 macroblock QP delta is out of range"}
        }

        let qp = .qp + delta
        .qp = qp < 0 ? qp + count : qp >= count ? qp - count : qp
    }

    // Reports whether every inter partition of the macroblock is at least 8x8.
    mtd const allowsTransform8x8(mb: *Mb)->bool
    {
        if mb.directMb
        {
            return .dec!.sps!.direct8x8Inference
        }

        if mb.shape != Shape8x8
        {
            return true
        }

        for quad in 4_u64
        {
            if mb.subDirect[quad]
            {
                if not .dec!.sps!.direct8x8Inference
                {
                    return false
                }
            }
            else if mb.subShape[quad] != Sub8x8
            {
                return false
            }
        }

        return true
    }

    // Parses the prediction of an intra macroblock; `mbType` is already in the intra space.
    mtd parseIntraMb(mb: *Mb, mbType: u32, fromCabac: bool) fail
    {
        let dec = unwrap .dec
        let pps = unwrap dec.pps
        let sps = unwrap dec.sps
        if mbType > 25
        {
            fail InvalidFormatError{"H.264 intra macroblock type is out of range"}
        }

        if mbType == 25
        {
            mb.class = MbClassIPcm
            try .parsePcm(mb)
            return
        }

        if mbType == 0
        {
            // The 8x8 transform turns Intra_4x4 into Intra_8x8, with four coded modes.
            if pps.transform8x8
            {
                if fromCabac
                {
                    mb.transform8x8 = .transformFlagCabac(mb) != 0
                }
                else
                {
                    mb.transform8x8 = .bits.bit() != 0
                }
            }

            mb.class = mb.transform8x8 ? MbClassIntra8x8 : MbClassIntra4x4
            if mb.transform8x8
            {
                for quad in 4_s32
                {
                    // The neighbor derivation anchors on the top-left 4x4 block of the
                    // quadrant, section 8.3.2.1.
                    let bx   = (quad & 1) * 2
                    let by   = (quad >> 1) * 2
                    let mode = .parseIntraMode(mb, by * 4 + bx, fromCabac)
                    mb.intraModes[cast(u64, (by * 4 + bx))]           = cast(u8, mode)
                    mb.intraModes[cast(u64, (by * 4 + bx + 1))]       = cast(u8, mode)
                    mb.intraModes[cast(u64, ((by + 1) * 4 + bx))]     = cast(u8, mode)
                    mb.intraModes[cast(u64, ((by + 1) * 4 + bx + 1))] = cast(u8, mode)
                }
            }
            else
            {
                for coded in 16_s32
                {
                    let raster = cast(s32, CodedToRaster4[coded])
                    let mode   = .parseIntraMode(mb, raster, fromCabac)
                    mb.intraModes[cast(u64, raster)] = cast(u8, mode)
                }
            }
        }
        else
        {
            mb.class   = MbClassIntra16x16
            mb.i16Mode = (mbType - 1) % 4
            let helper = (mbType - 1) / 4
            if sps.isMonochrome() and helper % 3 != 0
            {
                fail InvalidFormatError{"monochrome H.264 macroblock declares coded chroma"}
            }

            // The chroma part of the type says nothing in 4:4:4: the colour planes take the
            // luma pattern, and the residual syntax never reads a chroma pattern again.
            mb.cbpChroma = sps.hasSubsampledChroma() ? helper % 3 : 0
            mb.cbpLuma   = helper >= 3 ? 15 : 0
        }

        // A 4:4:4 colour plane is predicted with the luma modes of the macroblock, so no chroma
        // prediction mode is coded at all.
        if not sps.hasSubsampledChroma()
        {
            return
        }

        if fromCabac
        {
            mb.chromaMode = .chromaModeCabac(mb)
        }
        else
        {
            mb.chromaMode = .bits.ue()
            if mb.chromaMode > 3
            {
                fail InvalidFormatError{"H.264 chroma prediction mode is out of range"}
            }
        }
    }

    // Parses one intra 4x4 or 8x8 prediction mode; `raster` is the block's raster index.
    mtd parseIntraMode(mb: *Mb, raster: s32, fromCabac: bool)->u32
    {
        let bx = raster & 3
        let by = raster >> 2

        // The prediction is the smaller of the neighbor modes, section 8.3.1.1. A neighbor in
        // an available macroblock that is not Intra_4x4/8x8 contributes DC, but a missing
        // neighbor forces the whole prediction to DC: the -1 it reports wins the minimum.
        let modeA     = .neighborIntraMode(mb, bx - 1, by)
        let modeB     = .neighborIntraMode(mb, bx, by - 1)
        var predicted = Math.min(modeA, modeB)
        if predicted < 0
        {
            predicted = cast(s32, IntraDc)
        }

        var mode: u32
        if fromCabac
        {
            mode = .intraModeCabac(cast(u32, predicted))
        }
        else
        {
            if .bits.bit()
            {
                mode = cast(u32, predicted)
            }
            else
            {
                let rem = .bits.read(3)
                mode = rem < cast(u32, predicted) ? rem : rem + 1
            }
        }

        return mode
    }

    // Returns the intra prediction mode of the block at `rx`, `ry` relative to the macroblock:
    // -1 when the neighbor is missing, DC when it exists without per-block modes.
    mtd const neighborIntraMode(mb: *Mb, rx, ry: s32)->s32
    {
        if rx >= 0 and ry >= 0
        {
            return cast(s32, mb.intraModes[cast(u64, (ry * 4 + rx))])
        }

        let neighbor = rx < 0 ? ref .neighbors.a : ref .neighbors.b
        if not neighbor.available
        {
            return -1
        }

        let dec  = unwrap .dec
        let info = unwrap neighbor.info
        let neighborClass = info.class
        if not info.composed
        {
            if neighborClass == MbClassInter and dec.pps!.constrainedIntra
            {
                return -1
            }

            if neighborClass != MbClassIntra4x4 and neighborClass != MbClassIntra8x8
            {
                return cast(s32, IntraDc)
            }
        }

        return cast(s32, dec.intraModes[neighbor.blockBase + cast(u64, ry & 3) * dec.gridPitch + cast(u64, rx & 3)])
    }

    // Reads the raw samples of an I_PCM macroblock.
    mtd parsePcm(mb: *Mb) fail
    {
        // The samples lie with the residual of intra macroblocks.
        let isPartitioned = .partitions.isUsed
        if isPartitioned
        {
            if not .partitions.present[0]
            {
                fail InvalidFormatError{"H.264 raw macroblock lost the data partition of its samples"}
            }

            Core.swap(ref .bits, ref .partitions.bits[0])
        }

        defer if isPartitioned
        {
            Core.swap(ref .bits, ref .partitions.bits[0])
        }

        let dec   = unwrap .dec
        var frame = unwrap dec.current
        if .pair.isField
        {
            frame = unwrap frame.fields[.pair.isBottom ? 1 : 0]
        }

        if .isCabac
        {
            // PCM samples are raw bits even in CABAC slices. They start at the byte boundary after
            // the last bit in the arithmetic decoder's offset, which the encoder's flush ended on.
            let start    = cast(u64, unwrap .cabac.data - .bits.data.buffer)
            let consumed = .cabac.position * 8 + cast(u64, Swag.trailingZeros(.cabac.low)) - 16
            .bits.bitPos = start * 8 + ((consumed + 7) & ~7_u64)
        }

        while .bits.bitPos & 7 != 0
        {
            if .bits.bit() != 0
            {
                fail InvalidFormatError{"H.264 PCM alignment bits are not zero"}
            }
        }

        let chroma      = dec.sps!.chromaArrayType == 0 ? 0_u32 : 2_u32
        let sampleCount = 256 + chroma * (256 >> cast(u32, dec.sps.chromaShift() + dec.sps.chromaShiftY()))
        if .bits.overran or .bits.bitPos + sampleCount * dec.sps.bitDepth > .bits.data.count * 8
        {
            fail InvalidFormatError{"H.264 PCM macroblock is truncated"}
        }

        if dec.sps.bitDepth > 8
        {
            .readPcmSamples!{u16}(mb, frame)
        }
        else
        {
            .readPcmSamples!{u8}(mb, frame)
        }

        // A PCM macroblock counts as fully coded for every prediction that looks at it.
        for ref value in mb.nzLuma
        {
            deref value = 16
        }

        for ref value in mb.nzCb
        {
            deref value = 16
        }

        for ref value in mb.nzCr
        {
            deref value = 16
        }

        for ref value in mb.codedBlocks
        {
            deref value = 1
        }

        // The entropy contexts of its neighbors read every block of it as coded.
        mb.cbpLuma   = 15
        mb.cbpChroma = dec.sps.hasSubsampledChroma() ? 2 : 0
        mb.dcFlags   = [1, 1, 1]
        .lastQpDelta = 0
        if .isCabac
        {
            let offset = .bits.bitPos >> 3
            .cabac.start(.bits.data.buffer + offset, .bits.data.count - offset)
        }

        // I_PCM uses QP zero for deblocking. The next coded macroblock inherits the slice QP.
        mb.qp = dec.sps.qpOffset()
    }

    private mtd readPcmSamples!{T}(mb: *Mb, frame: *Frame)
    {
        let sps = unwrap .dec!.sps
        for row in 16_s32
        {
            .readPcmRow!{T}(frame.lumaAt!{T}(mb.mbX * 16, mb.mbY * 16 + row), 16, sps.bitDepth)
        }

        if sps.chromaArrayType == 0
        {
            return
        }

        let chromaMbWidth  = 16 >> sps.chromaShift()
        let chromaMbHeight = 16 >> sps.chromaShiftY()
        for plane in 2_u32
        {
            for row in chromaMbHeight
            {
                .readPcmRow!{T}(frame.chromaAt!{T}(plane, mb.mbX * chromaMbWidth, mb.mbY * chromaMbHeight + row), cast(u64, chromaMbWidth), sps.bitDepth)
            }
        }
    }

    // Reads one row of raw samples, which the caller found to be there.
    #[Swag.Inline]
    private mtd readPcmRow!{T}(destination: [*] T, width: u64, bitDepth: u32)
    {
        #static if T == u8
        {
            // Eight-bit samples stay on byte boundaries.
            Memory.copy(destination, .bits.data.buffer + (.bits.bitPos >> 3), width)
            .bits.bitPos += width * 8
        }
        else
        {
            for column in width
            {
                destination[column] = cast(T, .bits.read(bitDepth))
            }
        }
    }

    // Parses the prediction of one P macroblock; `mbType` is the inter code 0..4.
    mtd parseInterMbP(mb: *Mb, mbType: u32) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        if mbType > 4
        {
            fail InvalidFormatError{"H.264 P macroblock type is out of range"}
        }

        switch mbType
        {
        case 0:
            mb.shape = Shape16x16
            try .parsePartitions(mb, 1)

        case 1:
            mb.shape = Shape16x8
            try .parsePartitions(mb, 2)

        case 2:
            mb.shape = Shape8x16
            try .parsePartitions(mb, 2)

        default:

            // P_8x8 and P_8x8ref0 differ only in reference coding.
            mb.shape = Shape8x8
            for quad in 4_u64
            {
                let sub = .isCabac ? .subMbTypePCabac() : .bits.ue()
                if sub > 3
                {
                    fail InvalidFormatError{"H.264 P sub-partition type is out of range"}
                }

                mb.subShape[quad]  = cast(u8, sub)
                mb.subDirect[quad] = false
            }

            try .parseSubPartitions(mb, refZero: mbType == 4)
        }
    }

    // Parses the prediction of one B macroblock; `mbType` is the inter code 0..22.
    mtd parseInterMbB(mb: *Mb, mbType: u32) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        if mbType > 22
        {
            fail InvalidFormatError{"H.264 B macroblock type is out of range"}
        }

        if mbType == 0
        {
            mb.directMb = true
            mb.shape    = Shape16x16
            .deriveDirect(mb, -1)
            return
        }

        if mbType == 22
        {
            mb.shape = Shape8x8
            for quad in 4_u64
            {
                let sub = .isCabac ? .subMbTypeBCabac() : .bits.ue()
                if sub > 12
                {
                    fail InvalidFormatError{"H.264 B sub-partition type is out of range"}
                }

                mb.subType[quad] = cast(u8, sub)
                if sub == 0
                {
                    mb.subDirect[quad] = true
                    mb.subShape[quad]  = Sub8x8
                }
                else
                {
                    mb.subDirect[quad] = false
                    mb.subShape[quad]  = BSubShape[sub]
                }
            }

            try .parseSubPartitionsB(mb)
            return
        }

        // Table 7-14: two-partition and one-partition types with their list usage.
        mb.shape = BShapes[mbType]
        try .parsePartitionsB(mb, mbType)
    }

    // Parses references and vectors for P partitions; `count` is 1 or 2.
    mtd parsePartitions(mb: *Mb, count: u32) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        var refs: [2] s32
        for part in cast(u64, count)
        {
            refs[part] = try .parseRefIdx(mb, 0, cast(u32, part))
            .markCtxRef(mb, 0, cast(u32, part), refs[part])
        }

        for part in cast(u64, count)
        {
            let geometry = .partGeometry(mb.shape, cast(u32, part))
            let mvd      = try .parseMvd(mb, 0, geometry.x4, geometry.y4)
            .applyMotion(mb, 0, cast(u32, part), refs[part], mvd)

            // A P partition never uses list 1; writing that down keeps the deblocking
            // reference comparison off stale values from an earlier picture.
            var zero: [2] s16
            .assignMotion(mb, 1, geometry.x4, geometry.y4, geometry.w4, geometry.h4, -1, zero, zero, false)
        }
    }

    // Records the parsed reference of a partition for the entropy contexts of what follows.
    mtd markCtxRef(mb: *Mb, list: u32, part: u32, refIdx: s32)
    {
        let geometry = .partGeometry(mb.shape, part)
        for quadY in 2_s32
        {
            for quadX in 2_s32
            {
                let inPartX = quadX * 2 >= geometry.x4 and quadX * 2 < geometry.x4 + geometry.w4
                let inPartY = quadY * 2 >= geometry.y4 and quadY * 2 < geometry.y4 + geometry.h4
                if inPartX and inPartY
                {
                    mb.ctxRef[list, cast(u64, (quadY * 2 + quadX))] = cast(s8, refIdx)
                }
            }
        }
    }

    // Geometry of partition `part` for a one- or two-way shape.
    mtd const partGeometry(shape: u8, part: u32)->PartGeom
    {
        var result: #returntype
        result.w4 = 4
        result.h4 = 4
        if shape == Shape16x8
        {
            result.h4   = 2
            result.y4   = part == 0 ? 0 : 2
            result.hint = part == 0 ? 1 : 2
        }
        else if shape == Shape8x16
        {
            result.w4   = 2
            result.x4   = part == 0 ? 0 : 2
            result.hint = part == 0 ? 3 : 4
        }

        return result
    }

    // Applies one parsed partition motion: prediction plus difference, then the job.
    mtd applyMotion(mb: *Mb, list: u32, part: u32, refIdx: s32, mvd: [2] s16)
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let geometry    = .partGeometry(mb.shape, part)
        let predicted   = .predictMv(mb, list, geometry.x4, geometry.y4, geometry.w4, refIdx, geometry.hint)
        var mv: [2] s16 = [cast #wrap(s16, (cast(s32, predicted[0]) + cast(s32, mvd[0]))), cast #wrap(s16, (cast(s32, predicted[1]) + cast(s32, mvd[1])))]
        .assignMotion(mb, list, geometry.x4, geometry.y4, geometry.w4, geometry.h4, refIdx, mv, mvd, false)

        // Jobs merge the two lists: the first list to arrive creates the job, the second
        // completes it.
        var found = false
        for index in mb.jobCount where .jobAt(mb, index).x == geometry.x4 * 4 and .jobAt(mb, index).y == geometry.y4 * 4
        {
            let job = .jobAt(mb, index)
            job.refIdx[list] = cast(s8, refIdx)
            job.mv[list, 0]  = mv[0]
            job.mv[list, 1]  = mv[1]
            found = true
            break
        }

        if not found
        {
            var refs: [2] s8 = [-1, -1]
            refs[list] = cast(s8, refIdx)
            var zero: [2] s16
            .addJob(mb, geometry.x4, geometry.y4, geometry.w4, geometry.h4, refs, list == 0 ? mv : zero, list == 1 ? mv : zero)
        }
    }

    // Parses one reference index for `list`.
    mtd parseRefIdx(mb: *Mb, list: u32, part: u32)->s32 fail
    {
        let active = .refCount[list]
        if active <= 1
        {
            return 0
        }

        var value: u32
        if .isCabac
        {
            let geometry = .partGeometry(mb.shape, part)
            value = .refIdxCabac(mb, list, geometry.x4, geometry.y4)
        }
        else if active == 2
        {
            value = 1 - .bits.bit()
        }
        else
        {
            value = .bits.ue()
        }

        if value >= active
        {
            fail InvalidFormatError{"H.264 reference index exceeds the active reference count"}
        }

        return cast(s32, value)
    }

    // Parses one motion vector difference for a partition whose top-left block is at
    // `x4`, `y4`.
    mtd parseMvd(mb: *Mb, list: u32, x4, y4: s32)->[2] s16 fail
    {
        var result: #returntype
        if .isCabac
        {
            result = .mvdCabac(mb, list, x4, y4)
        }
        else
        {
            let x = .bits.se()
            let y = .bits.se()
            if x < -8192 or x > 8191 or y < -2048 or y > 2047
            {
                fail InvalidFormatError{"H.264 motion vector difference is out of range"}
            }

            result = [cast(s16, x), cast(s16, y)]
        }

        return result
    }

    // Parses P_8x8 references and sub-partition vectors.
    mtd parseSubPartitions(mb: *Mb, refZero: bool) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        var refs: [4] s32
        for quad in 4_u64
        {
            refs[quad] = 0
            if not refZero
            {
                refs[quad] = try .parseSubRefIdx(mb, 0, cast(s32, quad))
            }

            mb.ctxRef[0, quad] = cast(s8, refs[quad])
        }

        for quad in 4_s32
        {
            try .parseSubMvs(mb, 0, quad, refs[quad])
            var zero: [2] s16
            .assignMotion(mb, 1, (quad & 1) * 2, (quad >> 1) * 2, 2, 2, -1, zero, zero, false)
        }
    }

    // Parses one 8x8 quadrant's reference index.
    mtd parseSubRefIdx(mb: *Mb, list: u32, quad: s32)->s32 fail
    {
        let active = .refCount[list]
        if active <= 1
        {
            return 0
        }

        var value: u32
        if .isCabac
        {
            value = .refIdxCabac(mb, list, (quad & 1) * 2, (quad >> 1) * 2)
        }
        else if active == 2
        {
            value = 1 - .bits.bit()
        }
        else
        {
            value = .bits.ue()
        }

        if value >= active
        {
            fail InvalidFormatError{"H.264 reference index exceeds the active reference count"}
        }

        return cast(s32, value)
    }

    // Parses the vectors of one 8x8 quadrant, sub-block by sub-block.
    mtd parseSubMvs(mb: *Mb, list: u32, quad: s32, refIdx: s32) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        let qx        = (quad & 1) * 2
        let qy        = (quad >> 1) * 2
        let shape     = mb.subShape[quad]
        var partCount = 1_s32
        if shape == Sub8x4 or shape == Sub4x8
        {
            partCount = 2
        }
        else if shape == Sub4x4
        {
            partCount = 4
        }

        for part in partCount
        {
            var x4 = qx
            var y4 = qy
            var w4 = 2_s32
            var h4 = 2_s32
            switch shape
            {
            case Sub8x4:
                h4 = 1
                y4 += part

            case Sub4x8:
                w4 = 1
                x4 += part

            case Sub4x4:
                w4 = 1
                h4 = 1
                x4 += part & 1
                y4 += part >> 1

            default:
                break
            }

            let mvd         = try .parseMvd(mb, list, x4, y4)
            let predicted   = .predictMv(mb, list, x4, y4, w4, refIdx, 0)
            var mv: [2] s16 = [cast #wrap(s16, (cast(s32, predicted[0]) + cast(s32, mvd[0]))), cast #wrap(s16, (cast(s32, predicted[1]) + cast(s32, mvd[1])))]
            .assignMotion(mb, list, x4, y4, w4, h4, refIdx, mv, mvd, false)

            var refs: [2] s8 = [-1, -1]
            refs[list] = cast(s8, refIdx)
            var zero: [2] s16
            if list == 0
            {
                .addJob(mb, x4, y4, w4, h4, refs, mv, zero)
            }
            else
            {
                var found = false
                for index in mb.jobCount where .jobAt(mb, index).x == x4 * 4 and
                                               .jobAt(mb, index).y == y4 * 4 and
                                               .jobAt(mb, index).width == w4 * 4 and
                                               .jobAt(mb, index).height == h4 * 4
                {
                    let job = .jobAt(mb, index)
                    job.refIdx[1] = cast(s8, refIdx)
                    job.mv[1, 0]  = mv[0]
                    job.mv[1, 1]  = mv[1]
                    found         = true
                    break
                }

                if not found
                {
                    .addJob(mb, x4, y4, w4, h4, refs, zero, mv)
                }
            }
        }
    }

    // Parses the two-partition and one-partition B macroblocks, Table 7-14.
    mtd parsePartitionsB(mb: *Mb, mbType: u32) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        // Which lists each partition uses: bit 0 list 0, bit 1 list 1.
        let usage     = BListUsage[mbType]
        let partCount = mb.shape == Shape16x16 ? 1_u32 : 2_u32

        var refs: [2, 2] s32
        for list in 2_u32
        {
            for part in partCount
            {
                let use = (usage >> cast(u32, (part + list * 4))) & 1
                if use != 0
                {
                    refs[list, part] = try .parseRefIdx(mb, list, part)
                    .markCtxRef(mb, list, part, refs[list, part])
                }
                else
                {
                    refs[list, part] = -1
                }
            }
        }

        // A partition that does not use a list writes its absence in the same pass, so a later
        // partition's contexts and prediction see it exactly as decoded order dictates.
        for list in 2_u32
        {
            for part in partCount
            {
                if refs[list, part] >= 0
                {
                    let geometry = .partGeometry(mb.shape, part)
                    let mvd      = try .parseMvd(mb, list, geometry.x4, geometry.y4)
                    .applyMotion(mb, list, part, refs[list, part], mvd)
                }
                else
                {
                    let geometry = .partGeometry(mb.shape, part)
                    var zero: [2] s16
                    .assignMotion(mb, list, geometry.x4, geometry.y4, geometry.w4, geometry.h4, -1, zero, zero, false)
                }
            }
        }
    }

    // Parses B_8x8 references and sub-partition vectors.
    mtd parseSubPartitionsB(mb: *Mb) fail
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        var refs: [2, 4] s32
        for list in 2_u32
        {
            for quad in 4_s32
            {
                refs[list, quad] = -1
                if mb.subDirect[quad]
                {
                    continue
                }

                let sub = .bSubIndex(mb, quad)
                let use = (BSubListUsage[sub] >> list) & 1
                if use != 0
                {
                    refs[list, quad] = try .parseSubRefIdx(mb, list, quad)
                    mb.ctxRef[list, cast(u64, quad)] = cast(s8, refs[list, quad])
                }
            }
        }

        // Direct quadrants derive before any vector parses, so their motion can serve as
        // prediction neighbors exactly as decoded order dictates.
        for quad in 4_s32 where mb.subDirect[quad]
        {
            .deriveDirect(mb, quad)
        }

        // Decoding order still hides a direct quadrant from the quadrant before it: the block above
        // and to the right of a sub-partition in the left half has to read as not decoded yet, or
        // it would replace the top-left neighbor in the prediction.
        for list in 2_u64
        {
            if mb.subDirect[1]
            {
                mb.motionMask[list] &= ~(1_u32 << 2)
            }

            if mb.subDirect[3]
            {
                mb.motionMask[list] &= ~(1_u32 << 10)
            }
        }

        // A quadrant that does not use a list writes its absence in the same pass, so a later
        // quadrant's contexts and prediction see it exactly as decoded order dictates.
        for list in 2_u32
        {
            for quad in 4_s32
            {
                if mb.subDirect[quad]
                {
                    continue
                }

                if refs[list, quad] >= 0
                {
                    try .parseSubMvs(mb, list, quad, refs[list, quad])
                }
                else
                {
                    var zero: [2] s16
                    .assignMotion(mb, list, (quad & 1) * 2, (quad >> 1) * 2, 2, 2, -1, zero, zero, false)
                }
            }
        }
    }

    // Returns the parsed sub-type index of a B quadrant, for its list usage.
    mtd const bSubIndex(mb: *Mb, quad: s32)->u64 => cast(u64, mb.subType[quad])

    // Writes the completed macroblock's summary for its neighbors and the filter.
    // Classifies how finely the motion regions cut an inter macroblock.
    //
    // The regions tile the macroblock, so none narrower or shorter than eight samples means
    // every quadrant lies inside one of them.
    mtd innerMotionOf(mb: *Mb)->u8
        where mb.extraJobs keeps me
        where ends any Decoder.parsedExtraJobs
    {
        if mb.class != MbClassInter
        {
            return InnerMotionBlock
        }

        if mb.jobCount == 1
        {
            return InnerMotionWhole
        }

        for index in mb.jobCount
        {
            let job = .jobAt(mb, index)
            if job.width < 8 or job.height < 8
            {
                return InnerMotionBlock
            }
        }

        return InnerMotionQuadrant
    }

    mtd bookkeepMb(mb: *Mb)
    {
        let dec  = unwrap .dec
        let info = ref dec.mbInfo[.neighbors.mbIndex]
        info.class        = mb.class
        info.cbpLuma      = cast(u8, mb.cbpLuma)
        info.cbpChroma    = cast(u8, mb.cbpChroma)
        info.qp           = cast(u8, mb.qp)
        info.chromaMode   = cast(u8, mb.chromaMode)
        info.transform8x8 = mb.transform8x8
        info.skipped      = mb.skipped
        info.direct       = mb.directMb or (mb.skipped and .header.type == SliceTypeB)
        info.sliceId      = .sliceId
        info.deblockIdc   = cast(u8, .header.deblockIdc)
        info.alphaOffset  = cast(s8, .header.alphaOffset)
        info.betaOffset   = cast(s8, .header.betaOffset)
        info.switching    = .header.switching.isUsed and mb.class == MbClassInter
        info.uniform      = mb.class == MbClassInter and mb.jobCount == 1 and mb.cbpLuma == 0 and not info.switching
        info.innerMotion  = info.switching ? InnerMotionBlock : .innerMotionOf(mb)
        info.compact      = mb.skipped and .header.type == SliceTypeP and not dec.interlaced

        if info.compact
        {
            .bookkeepSkippedPMb(mb)
            return
        }

        let mbIdx = .neighbors.mbIndex

        // The per-block state the next macroblocks' contexts and the filter read. A grid row of
        // four blocks is one 32-bit word, and the macroblock's own arrays are laid out the same
        // way, so a row moves as a word instead of four bytes.
        let perBlockModes = mb.class == MbClassIntra4x4 or mb.class == MbClassIntra8x8
        let dcModes       = IntraDc * 0x01010101
        let modeWords     = cast([*] const u32, ref mb.intraModes[0])
        let nzWords       = cast([*] const u32, ref mb.nzLuma[0])
        let codedWords    = cast([*] const u32, ref mb.codedBlocks[0])

        // The grids are addressed from the macroblock's first block, a row further each time;
        // their storage is read once rather than on every row.
        let firstBlock = .neighbors.blockBase
        let rowStep    = dec.gridPitch
        let modesGrid  = dec.intraModes.storage() + firstBlock
        let nzGrid     = dec.nonZeroLuma.storage() + firstBlock
        let codedGrid  = dec.codedLuma.storage()
        for row in 4_u64
        {
            let offset = row * rowStep
            cast([*] u32, (modesGrid + offset))[0] = perBlockModes ? modeWords[row] : dcModes
            cast([*] u32, (nzGrid + offset))[0]    = nzWords[row]
            cast([*] u32, (codedGrid + ((firstBlock + offset) & dec.motionContextMask)))[0] = codedWords[row]
        }

        // A 4:4:4 colour plane has one block per luma block, and its counts go out on the
        // luma grid so the entropy contexts of the next macroblock read them there.
        if dec.sps!.is444()
        {
            for block in 16_u64
            {
                let index = firstBlock + (block >> 2) * rowStep + (block & 3)
                dec.nonZeroCb[index] = mb.nzCb[block]
                dec.nonZeroCr[index] = mb.nzCr[block]
            }
        }
        else if dec.sps.chromaArrayType != 0
        {
            // Two chroma blocks of a row are adjacent in both grids: one 16-bit word each.
            let cw       = dec.chromaPitch
            let rows     = cast(u64, dec.sps.chromaBlockRows())
            let index    = .neighbors.chromaBase
            let countsCb = cast([*] u16, ref mb.nzCb[0])
            let countsCr = cast([*] u16, ref mb.nzCr[0])
            let targetCb = dec.nonZeroCb.storage()
            let targetCr = dec.nonZeroCr.storage()
            cast([*] u16, (targetCb + index))[0]      = countsCb[0]
            cast([*] u16, (targetCb + index + cw))[0] = countsCb[1]
            cast([*] u16, (targetCr + index))[0]      = countsCr[0]
            cast([*] u16, (targetCr + index + cw))[0] = countsCr[1]
            if rows == 4
            {
                cast([*] u16, (targetCb + index + cw * 2))[0] = countsCb[2]
                cast([*] u16, (targetCb + index + cw * 3))[0] = countsCb[3]
                cast([*] u16, (targetCr + index + cw * 2))[0] = countsCr[2]
                cast([*] u16, (targetCr + index + cw * 3))[0] = countsCr[3]
            }
        }

        dec.dcFlags[mbIdx * 3]     = mb.dcFlags[0]
        dec.dcFlags[mbIdx * 3 + 1] = mb.dcFlags[1]
        dec.dcFlags[mbIdx * 3 + 2] = mb.dcFlags[2]

        // Intra neighbors have no motion. The entropy contexts and deblocking filter
        // resolve their macroblock class before reading an inter block's grids.

        // Export the motion the co-located prediction of later pictures reads. Only a reference
        // picture is ever read as a co-located one, so a picture nothing references — every
        // non-reference B picture of a pyramid — publishes none of it.
        if not dec.isRefPicture
        {
            return
        }

        let frame = unwrap dec.current
        if mb.class != MbClassInter
        {
            frame.colKind[mbIdx] = .Intra
            return
        }

        if mb.jobCount == 1
        {
            let job  = ref mb.firstJob
            let list = job.refIdx[0] >= 0 ? 0_u64 : 1_u64
            let referenceIndex = job.refIdx[list]
            frame.colKind[mbIdx]         = .Uniform
            frame.colMbMv[mbIdx * 2]     = job.mv[list, 0]
            frame.colMbMv[mbIdx * 2 + 1] = job.mv[list, 1]
            frame.colMbRef[mbIdx]        = referenceIndex
            frame.colMbPoc[mbIdx]        = referenceIndex >= 0 ? .activeRef(list, cast(u64, referenceIndex)).key : 0
            frame.colMbShort[mbIdx]      = referenceIndex >= 0 and not .activeRef(list, cast(u64, referenceIndex)).isLong ? 1 : 0
            return
        }

        frame.colKind[mbIdx] = .Blocks

        // Row by row from the first block of each grid row, the arrays read and written through
        // local pointers; a block's vector goes out as one word.
        let motions0 = dec.motionL0.storage()
        let motions1 = dec.motionL1.storage()
        let colRef   = frame.colRef.storage()
        let colMv    = cast([*] u32, frame.colMv.storage())
        let colPoc   = frame.colPoc.storage()
        let colShort = frame.colShort.storage()
        var rowIndex = firstBlock
        for _ in 4
        {
            for column in 4_u64
            {
                let index   = rowIndex + column
                let context = index & dec.motionContextMask
                var list    = 0_u64
                var entry   = ref motions0[context]
                if entry.refIdx < 0
                {
                    list  = 1
                    entry = ref motions1[context]
                }

                let referenceIndex = entry.refIdx
                colRef[index] = referenceIndex
                colMv[index]  = cast(u32, cast #bit (u16, entry.mvX)) | (cast(u32, cast #bit (u16, entry.mvY)) << 16)
                if referenceIndex >= 0
                {
                    let picture = .activeRef(list, cast(u64, referenceIndex))
                    colPoc[index]   = picture.key
                    colShort[index] = picture.isLong ? 0 : 1
                }
                else
                {
                    colPoc[index]   = 0
                    colShort[index] = 0
                }
            }

            rowIndex += rowStep
        }
    }

    // Publishes the uniform metadata of a P-skip macroblock four blocks at a time.
    mtd bookkeepSkippedPMb(mb: *Mb)
    {
        let dec   = unwrap .dec
        let job   = ref mb.firstJob
        let referenceIndex = job.refIdx[0]
        let poc   = referenceIndex >= 0 ? .refs[0, cast(u64, referenceIndex)].poc : 0
        let gw    = dec.gridPitch
        let zeros = Simd.splat(0_u8)
        let first = .neighbors.blockBase
        let coded = dec.codedLuma.storage()
        for row in 4_u64
        {
            Simd.storeLow4(coded + ((first + row * gw) & dec.motionContextMask), zeros)
        }

        // The lanes the deblocking filter compares for every block of this macroblock: each
        // list's vector and its reference identity in the high byte of the third lane.
        let ref1  = job.refIdx[1]
        let id0   = referenceIndex >= 0 ? .refs[0, cast(u64, referenceIndex)].identity : NoReferenceIdentity
        let id1   = ref1 >= 0 ? .refs[1, cast(u64, ref1)].identity : NoReferenceIdentity
        let mbIdx = .neighbors.mbIndex

        // Two packed halves rather than a vector assembled lane by lane through memory.
        let lanes = cast([*] u64, dec.skipMotion.storage()) + mbIdx * 2
        lanes[0] = packedMotion([job.mv[0, 0], job.mv[0, 1]], 0, id0)
        lanes[1] = packedMotion([job.mv[1, 0], job.mv[1, 1]], 0, id1)

        // Only a reference picture is read as a co-located one.
        if not dec.isRefPicture
        {
            return
        }

        let frame = unwrap dec.current
        frame.colKind[mbIdx]         = .Uniform
        frame.colMbMv[mbIdx * 2]     = job.mv[0, 0]
        frame.colMbMv[mbIdx * 2 + 1] = job.mv[0, 1]
        frame.colMbRef[mbIdx]        = referenceIndex
        frame.colMbPoc[mbIdx]        = poc
        frame.colMbShort[mbIdx]      = referenceIndex >= 0 and not .refs[0, cast(u64, referenceIndex)].isLong ? 1 : 0
    }

    // Parses every residual block of the macroblock with CAVLC coding, section 7.3.5.3.
    mtd parseResidualCavlc!{C}(mb: *Mb) fail
    {
        // A 4:4:4 macroblock codes its colour planes exactly as luma, one whole plane after
        // another and all three under the same coded block pattern.
        let planes = .dec!.sps!.is444() ? 3_u32 : 1_u32
        for plane in planes
        {
            try .parsePlaneResidualCavlc!{C}(mb, plane)
        }

        if planes > 1 or mb.cbpChroma == 0
        {
            return
        }

        if .dec.sps!.is422()
        {
            let residual = cast(*MbResidual422!{C}, unwrap mb.extraResidual)
            try .parseChromaResidualCavlc!{8, C}(mb, residual.dc.buffer, residual.ac.buffer)
        }
        else
        {
            let residual = mb.coefficients!{C}()
            try .parseChromaResidualCavlc!{4, C}(mb, residual.chromaDc.buffer, residual.chromaAc.buffer)
        }
    }

    mtd parseChromaResidualCavlc!{Blocks: u32, C}(mb: *Mb, dc, ac: [*] C) fail
    {
        // Chroma DC, both planes.
        for plane in 2_u64
        {
            let count = try residualCavlc!{Blocks, C}(ref .bits, Blocks == 8 ? -2 : -1, (dc + plane * Blocks)[0 until Blocks])
            mb.dcFlags[1 + plane] = count > 0 ? 1 : 0
        }

        // Chroma AC, both planes.
        if mb.cbpChroma == 2
        {
            for plane in 2_u64
            {
                let scale = .dequantRow4(mb, cast(u32, plane) + 1)
                for block in cast(s32, Blocks)
                {
                    let nC    = .chromaNc(mb, cast(u32, plane), block & 1, block >> 1)
                    var levels: [16] C
                    let count = try residualCavlc!{15, C}(ref .bits, nC, levels)
                    if count
                    {
                        storeLevels!{15, C}(ref levels, (ac + (plane * Blocks + cast(u64, block)) * 16)[0 until 16], ResidualOrderAc + .scanOrders, scale[0 until 16], 4)
                    }

                    if plane == 0
                    {
                        mb.nzCb[cast(u64, block)] = cast(u8, count)
                    }
                    else
                    {
                        mb.nzCr[cast(u64, block)] = cast(u8, count)
                    }
                }
            }
        }
    }

    // Parses the residual of one colour plane coded with the luma syntax, section 7.3.5.3.2.
    //
    // Only luma feeds the deblocking strength: the boundary filter reads the luma transform
    // coefficients whatever the chroma format, so a colour plane writes its nonzero counts for
    // the entropy contexts and nothing else.
    mtd parsePlaneResidualCavlc!{C}(mb: *Mb, plane: u32) fail
    {
        let storage   = .planeResidual!{C}(mb, plane)
        let isIntra16 = mb.class == MbClassIntra16x16
        let isLuma    = plane == 0
        if isIntra16
        {
            let nC    = .planeNc(mb, plane, 0, 0)
            let count = try residualCavlc!{16, C}(ref .bits, nC, storage.dc[0 until 16])
            mb.dcFlags[cast(u64, plane)] = count > 0 ? 1 : 0
            if count > 0 and isLuma
            {
                for block in 16_u64
                {
                    mb.codedBlocks[block] = 1
                }
            }
        }

        // Plane 4x4 or interleaved 8x8 blocks, one quadrant at a time.
        let scale4 = .dequantRow4(mb, plane)
        let scale8 = .dequantRow8(mb, plane)
        for quad in 4_s32
        {
            if (mb.cbpLuma & (1_u32 << cast(u32, quad))) == 0
            {
                continue
            }

            var quadAny = false
            for cell in 4_s32
            {
                let raster = (quad >> 1) * 8 + (quad & 1) * 2 + (cell >> 1) * 4 + (cell & 1)
                let bx     = raster & 3
                let by     = raster >> 2
                let nC     = .planeNc(mb, plane, bx, by)
                var levels: [16] C
                var count:  u32
                if isIntra16
                {
                    count = try residualCavlc!{15, C}(ref .bits, nC, levels)
                    if count
                    {
                        storeLevels!{15, C}(ref levels, (storage.ac + cast(u64, raster) * 16)[0 until 16], ResidualOrderAc + .scanOrders, scale4[0 until 16], 4)
                    }
                }
                else if mb.transform8x8
                {
                    // CAVLC codes an 8x8 block as four interleaved 4x4 blocks: the levels of
                    // this cell sit at every fourth position of the 8x8 scan.
                    count = try residualCavlc!{16, C}(ref .bits, nC, levels)
                    let block = storage.t8 + cast(u64, quad) * 64
                    for coefficient in 16_u64
                    {
                        let level = cast(s32, levels[coefficient])
                        if level == 0
                        {
                            continue
                        }

                        let position = cast(u64, ResidualOrder[ResidualOrder8x8 + .scanOrders + coefficient * 4 + cast(u64, cell)])
                        block[position] = dequantLevel!{C}(level, scale8[position], 6)
                    }
                }
                else
                {
                    count = try residualCavlc!{16, C}(ref .bits, nC, levels)
                    if count
                    {
                        storeLevels!{16, C}(ref levels, (storage.ac + cast(u64, raster) * 16)[0 until 16], ResidualOrder4x4 + .scanOrders, scale4[0 until 16], 4)
                    }
                }

                storage.nz[cast(u64, raster)] = cast(u8, count)
                if count > 0
                {
                    if isLuma
                    {
                        mb.codedBlocks[cast(u64, raster)] = 1
                    }

                    quadAny = true
                }
            }

            // An 8x8 transform quadrant is one coded unit: any coefficient marks all four
            // cells for the deblocking strength.
            if mb.transform8x8 and quadAny and isLuma
            {
                for cell in 4_s32
                {
                    let raster = (quad >> 1) * 8 + (quad & 1) * 2 + (cell >> 1) * 4 + (cell & 1)
                    mb.codedBlocks[cast(u64, raster)] = 1
                }
            }
        }
    }

    // Returns the quantizer of one colour plane of `mb`: luma is 0, and the two chroma planes
    // (or the two 4:4:4 colour planes) are 1 and 2.
    mtd planeQp(mb: *Mb, plane: u32)->s32
    {
        if plane == 0
        {
            return mb.qp
        }

        return chromaQpFor(mb.qp + .pps!.chromaQpOffset[cast(u64, plane) - 1], .dec!.sps!.qpOffset())
    }

    // TransformBypassModeFlag is selected by the luma QP, including for chroma residuals.
    #[Swag.Inline]
    mtd const usesTransformBypass(mb: *const Mb)->bool => mb.qp == 0 and .dec!.sps!.transformBypass

    // Returns the 4x4 dequantization factors of one colour plane of `mb`, in raster order.
    mtd dequantRow4(mb: *Mb, plane: u32)->[*] const u32
    {
        // A switching slice adds its levels to the transform of the prediction before scaling them.
        if .usesTransformBypass(mb) or (.header.switching.isUsed and mb.class == MbClassInter)
        {
            return BypassScale4.buffer
        }

        let list = cast(u64, plane + cast(u32, .header.colourPlaneId)) + (mb.class == MbClassInter ? 3_u64 : 0_u64)
        return cast([*] u32, ref .pps!.dequant4[list, cast(u64, .planeQp(mb, plane)), 0])
    }

    // Returns the 8x8 dequantization factors of one colour plane of `mb`, in raster order;
    // the list is the plane's intra one of Table 7-2, or the inter one beside it.
    mtd dequantRow8(mb: *Mb, plane: u32)->[*] const u32
    {
        if .usesTransformBypass(mb)
        {
            return BypassScale8.buffer
        }

        let list = cast(u64, plane + cast(u32, .header.colourPlaneId)) * 2 + (mb.class == MbClassInter ? 1_u64 : 0_u64)
        return cast([*] u32, ref .pps!.dequant8[list, cast(u64, .planeQp(mb, plane)), 0])
    }

    // Returns where one colour plane of `mb` keeps its coefficients and nonzero counts.
    mtd const planeResidual!{C}(mb: *Mb, plane: u32)->PlaneResidual!{C}
        where result from mb
    {
        if plane == 0
        {
            let residual = mb.coefficients!{C}()
            return PlaneResidual!{C}{residual.lumaDc.buffer, residual.lumaCoeffs.buffer, residual.lumaCoeffs.buffer, mb.nzLuma.buffer}
        }

        let side  = cast(*MbResidual444!{C}, unwrap mb.extraResidual)
        let index = cast(u64, plane) - 1
        return PlaneResidual!{C}{
            (side.dc).buffer + index * 16,
            (side.ac).buffer + index * 256,
            (side.t8).buffer + index * 256,
            plane == 1 ? (mb.nzCb).buffer : (mb.nzCr).buffer}
    }

    // Returns what the coded block flag of an 8x8 transform block reads from the neighbour block
    // at `rx`, `ry` relative to the macroblock, section 9.3.3.1.1.9.
    //
    // An 8x8 block has a neighbouring block only where the neighbouring macroblock also takes
    // the 8x8 transform; one that takes the 4x4 transform holds no 8x8 block to answer with, and
    // contributes nothing rather than the flag of a 4x4 block. Raw samples count as coded. This
    // rule is reachable only in 4:4:4, where an 8x8 block codes a flag of its own at all.
    mtd const blockNz8x8(mb: *Mb, plane: u32, rx, ry: s32)->s32
    {
        let value = .blockNz(mb, plane, rx, ry)
        if value < 0 or (rx >= 0 and ry >= 0)
        {
            return value
        }

        let info = rx < 0 ? unwrap .neighbors.a.info : unwrap .neighbors.b.info
        let half = info.composed ? 1_u8 << cast(u32, ry >> 1) : 0_u8
        if info.composed ? info.composedTransforms & half != 0 : info.transform8x8
        {
            return value
        }

        // The encoders [[Decoder.legacy444]] names took such a neighbor for a missing one.
        if .dec!.legacy444
        {
            return -1
        }

        let isPcm = info.composed ? info.composedPcm & half != 0 : info.class == MbClassIPcm
        return isPcm ? value : 0
    }

    // Predicted nonzero count for the block of one colour plane at macroblock-relative
    // `bx`, `by`, section 9.2.1.
    mtd const planeNc(mb: *Mb, plane: u32, bx, by: s32)->s32
    {
        let a = .blockNz(mb, plane, bx - 1, by)
        let b = .blockNz(mb, plane, bx, by - 1)
        if a >= 0 and b >= 0
        {
            return (a + b + 1) >> 1
        }

        if a >= 0
        {
            return a
        }

        if b >= 0
        {
            return b
        }

        return 0
    }

    // Returns the stored nonzero count of one colour plane's block at `rx`, `ry` relative to the
    // macroblock, or -1 when it is unavailable.
    mtd const blockNz(mb: *Mb, plane: u32, rx, ry: s32)->s32
    {
        if rx >= 0 and ry >= 0
        {
            let local = cast(u64, (ry * 4 + rx))
            if plane == 0
            {
                return cast(s32, mb.nzLuma[local])
            }

            return cast(s32, (plane == 1 ? mb.nzCb[local] : mb.nzCr[local]))
        }

        let neighbor = rx < 0 ? ref .neighbors.a : ref .neighbors.b
        if not neighbor.available
        {
            return -1
        }

        if neighbor.info!.compact or .hidesCounts(mb, neighbor)
        {
            return 0
        }

        let dec   = unwrap .dec
        let index = neighbor.blockBase + cast(u64, ry & 3) * dec.gridPitch + cast(u64, rx & 3)
        if plane == 0
        {
            return cast(s32, dec.nonZeroLuma[index])
        }

        return cast(s32, (plane == 1 ? dec.nonZeroCb[index] : dec.nonZeroCr[index]))
    }

    // Tells whether `mb` ignores the coefficients of `neighbor`: a constrained intra macroblock can
    // decode without the partition that holds the residual of inter ones.
    #[Swag.Inline]
    mtd const hidesCounts(mb: *Mb, neighbor: *const MbNeighbor)->bool => .partitions.hidesInter and mb.class != MbClassInter and neighbor.info!.class == MbClassInter

    // Predicted nonzero count for one chroma block.
    mtd const chromaNc(mb: *Mb, plane: u32, bx, by: s32)->s32
    {
        let a = .chromaBlockNz(mb, plane, bx - 1, by)
        let b = .chromaBlockNz(mb, plane, bx, by - 1)
        if a >= 0 and b >= 0
        {
            return (a + b + 1) >> 1
        }

        if a >= 0
        {
            return a
        }

        if b >= 0
        {
            return b
        }

        return 0
    }

    // Returns the stored nonzero count of the chroma block at `rx`, `ry` relative to the
    // macroblock, or -1 when unavailable.
    mtd const chromaBlockNz(mb: *Mb, plane: u32, rx, ry: s32)->s32
    {
        if rx >= 0 and ry >= 0
        {
            let local = cast(u64, (ry * 2 + rx))
            return cast(s32, (plane == 0 ? mb.nzCb[local] : mb.nzCr[local]))
        }

        let neighbor = rx < 0 ? ref .neighbors.a : ref .neighbors.b
        if not neighbor.available
        {
            return -1
        }

        if neighbor.info!.compact or .hidesCounts(mb, neighbor)
        {
            return 0
        }

        let dec   = unwrap .dec
        let index = neighbor.chromaBase + cast(u64, ry & (dec.sps!.chromaBlockRows() - 1)) * dec.chromaPitch + cast(u64, rx & 1)
        return cast(s32, (plane == 0 ? dec.nonZeroCb[index] : dec.nonZeroCr[index]))
    }
}

// Sentinel for "no reference" in a block's compact reference identity.
const NoReferenceIdentity = 0_s8

// Returns the reference index and identity of a block record as the one 16-bit lane they occupy.
//
// A record is two vectors then these two bytes, so a packed store publishing whole records has
// to present them as a lane rather than as two fields.
#[Swag.Inline]
func packedReferences(refIdx, refId: s8)->s16 => cast #bit (s16, (cast(u16, cast #bit (u8, refIdx)) | (cast(u16, cast #bit (u8, refId)) << 8)))

// Packs one block's motion record, laid out as `BlockMotion`, into one 64-bit word.
#[Swag.Inline]
func packedMotion(mv: [2] s16, refIdx, refId: s8)->u64
{
    return cast(u64, cast #bit (u16, mv[0])) | (cast(u64, cast #bit (u16, mv[1])) << 16) |
           (cast(u64, cast #bit (u16, packedReferences(refIdx, refId))) << 32)
}

// Partition shape of each B macroblock type 1..21, Table 7-14.
const BShapes: [23] u8 = [
    Shape16x16, Shape16x16, Shape16x16, Shape16x16,
    Shape16x8, Shape8x16, Shape16x8, Shape8x16, Shape16x8, Shape8x16,
    Shape16x8, Shape8x16, Shape16x8, Shape8x16, Shape16x8, Shape8x16,
    Shape16x8, Shape8x16, Shape16x8, Shape8x16, Shape16x8, Shape8x16,
    Shape8x8]

// List usage of each B macroblock type: bits 0..1 = partition 0/1 in list 0, bits 4..5 the
// same in list 1, Table 7-14.
const BListUsage: [23] u8 = [
    0x00,           // B_Direct_16x16, derived.
    0x01,           // B_L0_16x16.
    0x10,           // B_L1_16x16.
    0x11,           // B_Bi_16x16.
    0x03, 0x03,     // B_L0_L0_16x8, B_L0_L0_8x16.
    0x30, 0x30,     // B_L1_L1.
    0x21, 0x21,     // B_L0_L1.
    0x12, 0x12,     // B_L1_L0.
    0x23, 0x23,     // B_L0_Bi.
    0x32, 0x32,     // B_L1_Bi.
    0x13, 0x13,     // B_Bi_L0.
    0x31, 0x31,     // B_Bi_L1.
    0x33, 0x33,     // B_Bi_Bi.
    0x00]           // B_8x8, parsed separately.

// Sub-partition shape of each B sub-macroblock type, Table 7-18.
const BSubShape: [13] u8 = [
    Sub8x8,     // B_Direct_8x8.
    Sub8x8, Sub8x8, Sub8x8,
    Sub8x4, Sub4x8, Sub8x4, Sub4x8, Sub8x4, Sub4x8,
    Sub4x4, Sub4x4, Sub4x4]

// List usage of each B sub-macroblock type: bit 0 list 0, bit 1 list 1, Table 7-18.
const BSubListUsage: [13] u8 = [
    0,     // B_Direct_8x8, derived.
    1, 2, 3,
    1, 1, 2, 2, 3, 3,
    1, 2, 3]
