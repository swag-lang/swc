//! Format: H.265/HEVC decoder component.
//! Supported: Progressive YCbCr and monochrome pictures up to sixteen bits, I/P/B slices, tiles, wavefronts, dependent slice segments, PCM and lossless units, both in-loop filters, and the range extension tools.
//! Not supported: separate colour planes, and the multilayer, 3D, and screen content extensions.
//! Role: This file owns picture storage, edge extension, collocated motion, and planar export.
//
#global namespace Hevc
#global internal

using Core, Core.Errors, Core.Math, Pixel

// Padding kept around each plane so motion compensation can read past the picture edge.
//
// The luma interpolator reads three samples before a block and four after it, so a motion vector
// pointing just outside the picture still lands inside the padded storage once the edges are
// replicated. Longer excursions clamp through the bounded fallback of the interpolator.
const FramePadding = 80_u32

// Samples kept after the last row of a plane for loads that run past it.
const PlaneSlack = 16_u64

// The granularity the standard stores collocated motion at, clause 8.5.3.2.8.
//
// Temporal prediction rounds the collocated position down to a sixteen-sample grid, so a picture
// only has to keep one motion record per sixteen samples rather than one per prediction block.
const ColMotionLog2 = 4_u32

// Published when a picture will never finish, so nothing waits on it forever.
const FrameProgressFailed = -1_s32

// The motion one 16x16 region of a reference picture exports to temporal prediction.
//
// Scaling a temporal candidate needs the distance between the collocated picture and what that
// picture predicted from, so the record carries the referenced picture's order count rather than
// its index: the index means nothing once the reference lists have moved on.
struct ColMotion
{
    mv:          [2, 2] s16     // [list][component], in quarter samples.
    refPoc:      [2] s32        // Order count of the picture each list referred to.
    predFlags:   u8             // Bit 0 for list 0, bit 1 for list 1; zero for an intra region.
    longTermRef: u8             // Same bits, set when that reference was a long-term picture.
}

// How a picture is marked in the decoded picture buffer, clause 8.3.2.
enum FrameMarking
{
    Unused
    ShortTerm
    LongTerm
}

// One decoded picture: padded 4:2:0 planes at the stream's bit depth, plus the reference state
// and the collocated motion later pictures read from it.
//
// Samples are sixteen bits whatever the bit depth. A Main 10 stream needs ten, and holding eight
// and ten bit streams in one layout keeps the reconstruction free of a second set of paths.
struct Frame
{
    luma:          Array!{u16}     // Padded luma plane.
    chromaB:       Array!{u16}     // Padded blue-difference plane.
    chromaR:       Array!{u16}     // Padded red-difference plane.
    strideLuma:    u64
    strideChroma:  u64
    width:         u32     // Coded luma width, before the conformance window.
    height:        u32
    chromaWidth:   u32
    chromaHeight:  u32
    bitDepth:      u32     // Of the luma samples.
    chromaDepth:   u32     // Of the chroma ones.
    visibleWidth:  u32
    visibleHeight: u32
    cropLeft:      u32
    cropTop:       u32
    subWidthC:     u32
    subHeightC:    u32
    matrix:        YuvMatrix
    studioRange:   bool
    color:         FrameColor

    poc:          s32
    marking:      FrameMarking
    outputNeeded: bool     // The picture has not been handed to the consumer yet.
    isIrap:       bool
    noRaslOutput: bool

    heldByCaller:        u32     // The container still shows this picture.
    reconstructionHolds: u32     // Pictures still predicting from this one.

    // Reconstruction progress, in final coding tree block rows. A later picture waits on the rows
    // it predicts from rather than on the whole picture, which is what lets pictures overlap.
    progressRows:    s32
    progressWaiters: u32
    progressLock:    Swag.Mutex
    progressEvent:   Sync.Event

    colMotion: Array!{ColMotion}
    colWidth:  u32     // Collocated motion records per row.
    colHeight: u32
}

// Reference progress is counted in rows of this many luma lines, whatever the coding tree block.
const ProgressRowLog2 = 6_u32

impl Frame
{
    // Allocates or reuses storage for a picture of the sequence `sps` describes.
    mtd prepare(sps: *const Sps, monochrome = false)
    {
        .width         = sps.width
        .height        = sps.height
        .chromaWidth   = monochrome ? 0 : sps.width / sps.subWidthC
        .chromaHeight  = monochrome ? 0 : sps.height / sps.subHeightC
        .bitDepth      = sps.bitDepthLuma
        .chromaDepth   = sps.bitDepthChroma
        .visibleWidth  = sps.visibleWidth()
        .visibleHeight = sps.visibleHeight()
        .cropLeft      = sps.cropLeft
        .cropTop       = sps.cropTop
        .subWidthC     = sps.subWidthC
        .subHeightC    = sps.subHeightC
        .studioRange   = not sps.fullRange
        .color         = {range: not sps.hasVideoSignal ? .Unspecified : sps.fullRange ? .Full : .Limited,
                          primaries: sps.colourPrimaries,
                          transfer: sps.transferCharacteristics,
                          matrix: sps.matrixCoefficients,
                          chromaLocation: sps.chromaLocation}
        switch sps.matrixCoefficients
        {
        case 1:     .matrix = .Bt709
        case 9, 10: .matrix = .Bt2020
        case 5, 6:  .matrix = .Bt601
        case 0:     .matrix = sps.chromaFormatIdc == 3 ? .Identity : .Bt601
        default:    .matrix = sps.width >= 1280 or sps.height > 576 ? .Bt709 : .Bt601
        }

        .strideLuma   = cast(u64, (.width + FramePadding * 2))
        .strideChroma = cast(u64, (.chromaWidth + FramePadding * 2))

        // The packed interpolation loads read a few samples past the window they filter, which
        // at the last padded row is past the plane: the storage keeps a slack the count excludes.
        let lumaSize   = .strideLuma * cast(u64, (.height + FramePadding * 2))
        let chromaSize = monochrome ? 0 : .strideChroma * cast(u64, (.chromaHeight + FramePadding * 2))
        if .luma.count != lumaSize
        {
            .luma.reserve(lumaSize + PlaneSlack)
            .luma.resize(lumaSize)
        }

        if .chromaB.count != chromaSize
        {
            .chromaB.reserve(chromaSize + PlaneSlack)
            .chromaB.resize(chromaSize)
        }

        if .chromaR.count != chromaSize
        {
            .chromaR.reserve(chromaSize + PlaneSlack)
            .chromaR.resize(chromaSize)
        }

        .colWidth  = (.width + (1 << ColMotionLog2) - 1) >> ColMotionLog2
        .colHeight = (.height + (1 << ColMotionLog2) - 1) >> ColMotionLog2
        let records = cast(u64, .colWidth) * cast(u64, .colHeight)
        if .colMotion.count != records
        {
            .colMotion.resize(records)
        }

        .marking      = .Unused
        .outputNeeded = false
        if not .progressEvent.isValid()
        {
            .progressEvent.init(manual: true)
        }

        Atomic.exchange(ref .heldByCaller, 0)
        Atomic.exchange(ref .reconstructionHolds, 0)
        Atomic.exchange(ref .progressRows, 0)
    }

    // Returns a pointer to luma sample `(x, y)`, which may sit in the padding.
    #[Swag.Inline]
    mtd const lumaAt(x, y: s32)->maybe [*] const u16 => .luma.storage() + cast(u64, (y + cast(s32, FramePadding))) * .strideLuma + cast(u64, (x + cast(s32, FramePadding)))

    #[Swag.Inline]
    mtd lumaAtMutable(x, y: s32)->[*] u16 => .luma.storage() + cast(u64, (y + cast(s32, FramePadding))) * .strideLuma + cast(u64, (x + cast(s32, FramePadding)))

    #[Swag.Inline]
    mtd chromaAtMutable(plane: u32, x, y: s32)->[*] u16
    {
        let base = plane == 0 ? .chromaB.storage() : .chromaR.storage()
        return base + cast(u64, (y + cast(s32, FramePadding))) * .strideChroma + cast(u64, (x + cast(s32, FramePadding)))
    }

    // Returns the collocated motion of the region holding luma sample `(x, y)`.
    mtd const colMotionAt(x, y: s32)->ColMotion
    {
        let cx = Math.clamp(cast(u32, x) >> ColMotionLog2, 0, .colWidth - 1)
        let cy = Math.clamp(cast(u32, y) >> ColMotionLog2, 0, .colHeight - 1)
        return .colMotion[cast(u64, cy) * cast(u64, .colWidth) + cast(u64, cx)]
    }

    // Returns the progress value that covers the whole picture, padding included.
    #[Swag.Inline]
    mtd const progressComplete()->s32 => cast(s32, ((.height + 63) / 64)) + 1

    // Returns the progress value that says the first `lines` luma lines are final.
    #[Swag.Inline]
    func progressOfLines(lines: u32)->s32 => cast(s32, (lines >> ProgressRowLog2))

    // Publishes reconstruction progress and releases everything waiting for less than it.
    mtd publishProgress(rows: s32)
    {
        .progressLock.lock()
        Atomic.exchange(ref .progressRows, rows)

        // Only pay for the wake-up when a waiter registered itself: a picture nobody predicts
        // from would otherwise signal on every row.
        if .progressWaiters
        {
            .progressEvent.signal()
        }

        .progressLock.unlock()
    }

    // Waits until the first `rows` coding tree block rows are final, and returns the progress it
    // observed, which is [[FrameProgressFailed]] when the picture will never produce them.
    mtd waitProgress(rows: s32)->s32
    {
        var observed = Atomic.get(ref .progressRows)
        if observed >= rows or observed == FrameProgressFailed
        {
            return observed
        }

        .progressLock.lock()
        .progressWaiters += 1
        for
        {
            observed = Atomic.get(ref .progressRows)
            if observed >= rows or observed == FrameProgressFailed
            {
                break
            }

            .progressEvent.reset()
            .progressLock.unlock()
            .progressEvent.wait()
            .progressLock.lock()
        }

        .progressWaiters -= 1
        .progressLock.unlock()
        return observed
    }

    // Waits until luma line `lastLine` and every line above it are final, padding included.
    //
    // A line past the bottom is the bottom padding, which only a complete picture has; a line
    // above the top is the top padding, which the first published rows carry. A picture that
    // failed releases the wait as well: whoever predicted from it checks its outcome once, at
    // the end of its own picture.
    #[Swag.Inline]
    mtd waitLines(lastLine: s32)
    {
        var rows = .progressComplete()
        if lastLine < cast(s32, .height)
        {
            rows = (Math.max(lastLine, 0) >> ProgressRowLog2) + 1
        }

        if Atomic.get(ref .progressRows) < rows
        {
            discard .waitProgress(rows)
        }
    }

    // Replicates the picture edges into the padding of the rows that are final.
    //
    // Motion compensation reads the padding directly, so it has to hold the edge samples of every
    // row a prediction may reach before that row is published.
    mtd extendRows(firstRow, lastRow: u32)
    {
        .extendPlaneRows(.luma.storage(), .strideLuma, .width, .height, firstRow, lastRow)
        if not .chromaWidth
        {
            return
        }

        let fullHeight  = .subHeightC == 1
        let chromaFirst = fullHeight ? firstRow : firstRow / 2
        let chromaLast  = fullHeight ? lastRow : (lastRow + 1) / 2
        .extendPlaneRows(.chromaB.storage(), .strideChroma, .chromaWidth, .chromaHeight, chromaFirst, chromaLast)
        .extendPlaneRows(.chromaR.storage(), .strideChroma, .chromaWidth, .chromaHeight, chromaFirst, chromaLast)
    }

    // Replicates the top edge of every plane into its padding, once the first row is extended.
    mtd extendTopBorder()
    {
        .extendPlaneTop(.luma.storage(), .strideLuma)
        if .chromaWidth
        {
            .extendPlaneTop(.chromaB.storage(), .strideChroma)
            .extendPlaneTop(.chromaR.storage(), .strideChroma)
        }
    }

    private mtd const extendPlaneTop(plane: [*] u16, stride: u64)
    {
        let top = plane + cast(u64, FramePadding) * stride
        for offset in FramePadding
        {
            Memory.copy(plane + cast(u64, offset) * stride, top, stride * #sizeof(u16))
        }
    }

    // Replicates the bottom edge and, when it was not published earlier, the top edge.
    //
    // The side padding of every row is written by [[extendRows]] as the rows complete.
    mtd extendBorders(includeTop = true)
    {
        .extendPlaneBorders(.luma.storage(), .strideLuma, .height, includeTop)
        if not .chromaWidth
        {
            return
        }

        .extendPlaneBorders(.chromaB.storage(), .strideChroma, .chromaHeight, includeTop)
        .extendPlaneBorders(.chromaR.storage(), .strideChroma, .chromaHeight, includeTop)
    }

    private mtd const extendPlaneRows(plane: [*] u16, stride: u64, width, height, firstRow, lastRow: u32)
    {
        let last = Math.min(lastRow, height)
        for row in firstRow until last
        {
            // The row base sits at the start of the padding, so both sides are written with an
            // index that never goes below zero.
            let rowBase = plane + cast(u64, (row + FramePadding)) * stride
            let line    = rowBase + cast(u64, FramePadding)
            let left    = Simd.splat(line[0])
            let right   = Simd.splat(line[width - 1])

            // The padding is a multiple of eight samples wide, so both sides fill in whole vectors.
            var offset = 0_u32
            while offset < FramePadding
            {
                Simd.store(rowBase + cast(u64, offset), left)
                Simd.store(line + cast(u64, width) + cast(u64, offset), right)
                offset += 8
            }
        }
    }

    private mtd const extendPlaneBorders(plane: [*] u16, stride: u64, height: u32, includeTop: bool)
    {
        if includeTop
        {
            .extendPlaneTop(plane, stride)
        }

        let rowBytes = stride * #sizeof(u16)
        let bottom   = plane + cast(u64, (height + FramePadding - 1)) * stride
        for offset in FramePadding
        {
            Memory.copy(bottom + cast(u64, (offset + 1)) * stride, bottom, rowBytes)
        }
    }

    // Copies the visible picture into `target` as eight-bit planes.
    //
    // The renderer samples eight-bit planes, so a ten-bit picture is reduced on the way out with
    // the rounding the standard uses for a bit-depth decrease.
    mtd const writePlanar(target: *PlanarFrame)
    {
        let visibleWidth  = cast(s32, .visibleWidth)
        let visibleHeight = cast(s32, .visibleHeight)
        let monochrome    = not .chromaWidth
        let chromaShift   = monochrome or .subWidthC != 1 ? 1_s32 : 0_s32
        target.resize(visibleWidth, visibleHeight, chromaShift, fullHeightChroma: not monochrome and chromaShift != 0 and .subHeightC == 1)
        target.studioRange = .studioRange
        target.matrix      = .matrix

        .writePlanarTile(target, 0, 0)
        if monochrome
        {
            Memory.set(target.chromaB.storage(), 128, target.chromaB.count)
            Memory.set(target.chromaR.storage(), 128, target.chromaR.count)
        }
    }

    // Copies the visible picture with every bit of its samples.
    mtd const write(target: *DeepFrame)
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
    {
        let hasChroma   = .chromaWidth != 0
        let chromaShift = hasChroma and .subWidthC == 1 ? 0_s32 : 1_s32
        target.resize(cast(s32, .visibleWidth), cast(s32, .visibleHeight), chromaShift, hasChroma and chromaShift != 0 and .subHeightC == 1, .bitDepth, hasChroma ? .chromaDepth : .bitDepth)
        target.studioRange = .studioRange
        target.matrix      = .matrix

        func origin(plane: [*] const u16, stride: u64, left, top: u32)->[*] const u16
            => plane + (cast(u64, top) + FramePadding) * stride + left + FramePadding

        let source = origin(.luma.storage(), .strideLuma, .cropLeft * .subWidthC, .cropTop * .subHeightC)
        copyDeepPlane!{u16}(target.luma.toSlice(), target.strideLuma, Swag.makeSlice(source, .strideLuma * .visibleHeight), .strideLuma, target.strideLuma, .visibleHeight)
        if not hasChroma
        {
            target.clearChroma()
            return
        }

        let width = target.strideChroma
        let rows  = cast(u64, target.chromaHeight())
        copyDeepPlane!{u16}(target.chromaB.toSlice(), width, Swag.makeSlice(origin(.chromaB.storage(), .strideChroma, .cropLeft, .cropTop), .strideChroma * rows), .strideChroma, width, rows)
        copyDeepPlane!{u16}(target.chromaR.toSlice(), width, Swag.makeSlice(origin(.chromaR.storage(), .strideChroma, .cropLeft, .cropTop), .strideChroma * rows), .strideChroma, width, rows)
    }

    mtd const write(target: *PlanarFrame) => .writePlanar(target)

    // Reduces a visible tile directly into the destination grid, clipped to its edges.
    mtd const writePlanarTile(target: *PlanarFrame, x, y: s32)
    {
        .writePlanarRegion(target, x, y, 0, 0, cast(s32, .visibleWidth), cast(s32, .visibleHeight))
    }

    // Reduces a rectangle of the visible picture directly into the destination grid. Its source
    // and destination origins are aligned with chroma samples, and its right and bottom can clip.
    mtd const writePlanarRegion(target: *PlanarFrame, x, y, sourceLeft, sourceTop, sourceWidth, sourceHeight: s32)
    {
        let width  = Math.min(sourceWidth, target.width - x)
        let height = Math.min(sourceHeight, target.height - y)
        let left   = cast(s32, .cropLeft * .subWidthC) + sourceLeft
        let top    = cast(s32, .cropTop * .subHeightC) + sourceTop
        let yPitch = cast(u64, target.strideLuma)
        let yStart = cast(u64, y) * yPitch + cast(u64, x)
        .reducePlane(target.luma.storage() + yStart, yPitch, .luma.storage(), .strideLuma, left, top, width, height, .bitDepth - 8)
        if not .chromaWidth
        {
            return
        }

        let horizontal   = cast(s32, .subWidthC)
        let vertical     = cast(s32, .subHeightC)
        let chromaLeft   = left / horizontal
        let chromaTop    = top / vertical
        let chromaWidth  = (width + horizontal - 1) / horizontal
        let chromaHeight = (height + vertical - 1) / vertical
        let chromaPitch  = cast(u64, target.strideChroma)
        let chromaStart  = cast(u64, y / vertical) * chromaPitch + cast(u64, x / horizontal)
        let shift        = .chromaDepth - 8
        .reducePlane(target.chromaB.storage() + chromaStart, chromaPitch, .chromaB.storage(), .strideChroma, chromaLeft, chromaTop, chromaWidth, chromaHeight, shift)
        .reducePlane(target.chromaR.storage() + chromaStart, chromaPitch, .chromaR.storage(), .strideChroma, chromaLeft, chromaTop, chromaWidth, chromaHeight, shift)
    }

    // Copies original luma samples as full-range alpha, respecting the visible crop.
    mtd const writeAlphaRegion(target: *Image, x, y, sourceX, sourceY, sourceWidth, sourceHeight: s32)
    {
        let width  = Math.min(sourceWidth, target.width - x)
        let height = Math.min(sourceHeight, target.height - y)
        let left   = cast(s32, .cropLeft * .subWidthC) + sourceX
        let top    = cast(s32, .cropTop * .subHeightC) + sourceY
        let shift  = .bitDepth - 8
        for row in height
        {
            let samples  = unwrap .lumaAt(left, top + row)
            let position = cast(u64, target.height - 1 - y - row) * cast(u64, target.rowStride) + cast(u64, x)
            let output   = target.pixels.storage() + position
            var column   = 0_s32
            while column + 16 <= width
            {
                let low  = cast #bit(Simd.S16x8, Simd.load(samples + column) >> shift)
                let high = cast #bit(Simd.S16x8, Simd.load(samples + column + 8) >> shift)
                Simd.store(output + column, Simd.packUnsigned(low, high))
                column += 16
            }

            while column < width
            {
                output[column] = cast(u8, samples[column] >> shift)
                column         += 1
            }
        }
    }

    #[Swag.Inline]
    private mtd const packPlanarWide(low, high: Simd.U16x16)->Simd.U8x32
    {
        let packed = Simd.packUnsigned(cast #bit(Simd.S16x16, low), cast #bit(Simd.S16x16, high))

        // The pack alternates eight-sample groups within each 16-byte half.
        let order = cast(Simd.U64x4, [0, 2, 1, 3])
        return cast #bit(Simd.U8x32, Simd.permute(cast #bit(Simd.U64x4, packed), order))
    }

    private mtd const reducePlane(destination: [*] u8, destinationStride: u64, source: [*] const u16, sourceStride: u64, left, top, width, height: s32, shift: u32)
    {
        let origin = source + cast(u64, (top + cast(s32, FramePadding))) * sourceStride + cast(u64, (left + cast(s32, FramePadding)))
        if not shift
        {
            for row in height
            {
                let line   = origin + cast(u64, row) * sourceStride
                let out    = destination + cast(u64, row) * destinationStride
                var column = 0_s32
                while column + 32 <= width
                {
                    let low  = Simd.loadWide(line + column)
                    let high = Simd.loadWide(line + column + 16)
                    Simd.store(out + column, .packPlanarWide(low, high))
                    column += 32
                }

                if column + 16 <= width
                {
                    let low  = cast #bit(Simd.S16x8, Simd.load(line + column))
                    let high = cast #bit(Simd.S16x8, Simd.load(line + column + 8))
                    Simd.store(out + column, Simd.packUnsigned(low, high))
                    column += 16
                }

                while column < width
                {
                    out[column] = cast(u8, line[column])
                    column      += 1
                }
            }

            return
        }

        let rounding       = 1_u32 << (shift - 1)
        let maximum        = (256_u32 << shift) - 1
        let packedRounding = Simd.splat(cast(u16, rounding))
        let wideRounding   = Simd.splatWide(cast(u16, rounding))

        // Packing to bytes also clips samples that round up to 256.
        for row in height
        {
            let line   = origin + cast(u64, row) * sourceStride
            let out    = destination + cast(u64, row) * destinationStride
            var column = 0_s32
            while column + 32 <= width
            {
                let low  = Simd.addSaturating(Simd.loadWide(line + column), wideRounding) >> shift
                let high = Simd.addSaturating(Simd.loadWide(line + column + 16), wideRounding) >> shift
                Simd.store(out + column, .packPlanarWide(low, high))
                column += 32
            }

            if column + 16 <= width
            {
                let low  = cast #bit(Simd.S16x8, Simd.addSaturating(Simd.load(line + column), packedRounding) >> shift)
                let high = cast #bit(Simd.S16x8, Simd.addSaturating(Simd.load(line + column + 8), packedRounding) >> shift)
                Simd.store(out + column, Simd.packUnsigned(low, high))
                column += 16
            }

            while column < width
            {
                out[column] = cast(u8, (Math.min(cast(u32, line[column]) + rounding, maximum) >> shift))
                column      += 1
            }
        }
    }
}
