//! Format: H.264/AVC decoder component.
//! Supported: Progressive 8-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Interlacing, bit depths above 8, slice groups, data partitioning, scalable/multiview extensions, and transform bypass outside High 4:4:4 Predictive 4:2:0.
//! Role: This file owns reference-picture storage, cropping, planar export, and display conversion.
//
#global namespace H264
#global internal

using Core, Core.Errors, Core.Math

// Padding kept around each plane so motion compensation can read past the picture edge.
//
// The luma interpolator reads up to five samples beyond a block, so a motion vector pointing
// just outside the frame stays inside the padded storage once the edges are replicated. Longer
// excursions go through the bounded fallback of the interpolator instead.
const FramePadding = 32_s32

// Row progress a picture publishes while it is being reconstructed.
//
// A value of `n` means the first `n` macroblock rows hold their final samples and carry their
// side padding, and that the top padding is written once `n` is at least one. The completion
// value additionally covers the bottom padding, so a prediction reading past the picture waits
// for it. A failed picture publishes [[FrameProgressFailed]] so nothing waits on it forever.
const FrameProgressFailed = -1_s32

// Co-located motion read by direct B prediction.
struct ColMotion
{
    mv:      [2] s16
    ref:     s8
    poc:     s32
    isShort: bool
}

// One decoded picture: padded planes plus the reference and motion state the rest of the
// stream needs from it.
struct Frame
{
    luma:         Array!{u8}     // Padded luma plane.
    cb:           Array!{u8}     // Padded blue-difference plane.
    cr:           Array!{u8}     // Padded red-difference plane.
    lumaTarget:   maybe [*] u8        // Borrowed from one of the three owned planes.
    strideLuma:   u64
    strideChroma: u64
    mbWidth:      s32
    mbHeight:     s32
    matrix:       Pixel.YuvMatrix
    studioRange:  bool
    monochrome:   bool

    // Shifts from horizontal and vertical luma coordinates to chroma coordinates.
    chromaShift:  s32
    chromaShiftY: s32

    poc:                 s32     // Picture order count of the frame.
    frameNum:            u32
    isShortTerm:         bool
    isLongTerm:          bool
    longTermIdx:         s32
    frameNumWrap:        s32     // Recomputed for every slice against the current frame number.
    picNum:              s32
    heldByCaller:        u32     // The container still displays this frame; shared across pipeline lanes.
    reconstructionHolds: u32     // Parsed pictures still borrow this frame for reconstruction.
    parseProgress:       u32     // Zero while metadata is incomplete, one when ready, two on failure.

    // Reconstruction progress, in final macroblock rows. Prediction in a later picture waits on
    // it rather than on the whole picture, which is what lets consecutive pictures overlap.
    progressRows:    s32
    progressWaiters: u32
    progressLock:    Swag.Mutex
    progressEvent:   Sync.Event

    // Motion exported for co-located prediction in later B slices, one entry per 4x4 block:
    // the L0 motion when the block had one, its L1 motion otherwise.
    colMv:    Array!{s16}     // Two components per block.
    colRef:   Array!{s8}      // Reference index, or -1 for an intra or unpredicted block.
    colPoc:   Array!{s32}     // Picture order count of the referenced frame.
    colShort: Array!{u8}      // Whether the referenced frame was short-term.

    // A uniform P-skip exports the same co-located motion for all sixteen blocks. Keep it once
    // per macroblock so the serial entropy path does not write five full grids for still areas.
    colUniform: Array!{u8}
    colMbMv:    Array!{s16}
    colMbRef:   Array!{s8}
    colMbPoc:   Array!{s32}
    colMbShort: Array!{u8}
}

impl Frame
{
    // Allocates or reuses a picture of macroblocks with the specified chroma layout.
    mtd prepare(mbWidth, mbHeight, chromaShift: s32, chromaShiftY = -1_s32, monochrome = false)
    {
        .mbWidth      = mbWidth
        .mbHeight     = mbHeight
        .chromaShift  = chromaShift
        .chromaShiftY = chromaShiftY < 0 ? chromaShift : chromaShiftY
        .strideLuma   = cast(u64, (mbWidth * 16 + FramePadding * 2))
        .strideChroma = cast(u64, (mbWidth * (16 >> chromaShift) + FramePadding * 2))

        let lumaSize     = .strideLuma * cast(u64, (mbHeight * 16 + FramePadding * 2))
        let chromaSize   = .strideChroma * cast(u64, (mbHeight * (16 >> .chromaShiftY) + FramePadding * 2))
        let clearNeutral = monochrome and (not .monochrome or .cb.count != chromaSize)
        let crSize       = monochrome ? 0_u64 : chromaSize
        if .luma.count != lumaSize or .cb.count != chromaSize or .cr.count != crSize
        {
            .luma.resize(lumaSize)
            .cb.resize(chromaSize)
            .cr.resize(crSize)
        }

        // The RGB view shares one immutable neutral plane between its two chroma channels.
        if clearNeutral
        {
            Memory.set(.cb.storage(), 128, chromaSize)
        }

        .monochrome = monochrome

        .lumaTarget = .luma.storage()

        let blocks = cast(u64, mbWidth) * cast(u64, mbHeight) * 16
        if .colRef.count != blocks
        {
            .colMv.resize(blocks * 2)
            .colRef.resize(blocks)
            .colPoc.resize(blocks)
            .colShort.resize(blocks)

            let macroblocks = cast(u64, mbWidth) * cast(u64, mbHeight)
            .colUniform.resize(macroblocks)
            .colMbMv.resize(macroblocks * 2)
            .colMbRef.resize(macroblocks)
            .colMbPoc.resize(macroblocks)
            .colMbShort.resize(macroblocks)
        }

        .isShortTerm = false
        .isLongTerm  = false
        if not .progressEvent.isValid()
        {
            .progressEvent.init(manual: true)
        }

        Atomic.exchange(ref .heldByCaller, 0)
        Atomic.exchange(ref .parseProgress, 0)
        Atomic.exchange(ref .progressRows, 0)
        Swag.assert(Atomic.get(ref .reconstructionHolds) == 0)
    }

    // Applies the colour range and matrix signalled by the sequence set.
    mtd setColorSignal(sps: *const Sps)
    {
        .studioRange = not sps.fullRange
        switch sps.matrixCoefficients
        {
        case 1:     .matrix = .Bt709
        case 9, 10: .matrix = .Bt2020
        default:    .matrix = .Bt601
        }
    }

    // Returns the progress value that covers the whole picture, padding included.
    #[Swag.Inline]
    mtd const progressComplete()->s32 => .mbHeight + 1

    // Publishes reconstruction progress and releases everything waiting for less than it.
    mtd publishProgress(rows: s32)
    {
        .progressLock.lock()
        Atomic.exchange(ref .progressRows, rows)

        // Every macroblock row publishes, and with a picture per decoder lane that is thousands
        // of signals a second on a stream nobody is waiting on. Only pay for the wake-up when a
        // waiter registered itself.
        if .progressWaiters
        {
            .progressEvent.signal()
        }

        .progressLock.unlock()
    }

    // Waits until the first `rows` macroblock rows are final, and returns the progress it
    // observed, which is [[FrameProgressFailed]] when the picture will never produce them.
    //
    // The event stays manual so one publication releases every waiter. A waiter that still
    // needs more clears it under the lock before waiting again, which cannot lose a
    // publication because a publication takes the same lock; a waiter that leaves sets it
    // again so the others re-read the counter rather than sleeping through it.
    mtd awaitProgress(rows: s32)->s32
    {
        var value = Atomic.get(ref .progressRows)
        if value >= rows
        {
            return value
        }

        .progressLock.lock()
        .progressWaiters += 1
        while true
        {
            value = Atomic.get(ref .progressRows)
            if value >= rows or value == FrameProgressFailed
            {
                break
            }

            .progressEvent.reset()
            .progressLock.unlock()
            .progressEvent.wait()
            .progressLock.lock()
        }

        .progressWaiters -= 1
        if .progressWaiters
        {
            .progressEvent.signal()
        }

        .progressLock.unlock()
        return value
    }

    // Publishes the outcome of this picture's entropy parse: one when its metadata is complete,
    // two when it will never be. See [[Video.H264.Frame.awaitParse]] for why it takes the lock.
    mtd publishParse(state: u32)
    {
        .progressLock.lock()
        Atomic.exchange(ref .parseProgress, state)
        if .progressWaiters
        {
            .progressEvent.signal()
        }

        .progressLock.unlock()
    }

    // Waits until this picture's entropy parse has an outcome, and returns it.
    //
    // A B slice in direct mode predicts from the motion of its co-located picture, so it cannot
    // be parsed before that picture has been. That wait is on the critical path of every lane
    // decoding a B picture, and there are as many of those as there are lanes: spinning through
    // it burns the very cores the picture being waited for needs to finish, so it sleeps on the
    // same event reconstruction progress uses.
    mtd awaitParse()->u32
    {
        var value = Atomic.get(ref .parseProgress)
        if value
        {
            return value
        }

        .progressLock.lock()
        .progressWaiters += 1
        while true
        {
            value = Atomic.get(ref .parseProgress)
            if value
            {
                break
            }

            .progressEvent.reset()
            .progressLock.unlock()
            .progressEvent.wait()
            .progressLock.lock()
        }

        .progressWaiters -= 1
        if .progressWaiters
        {
            .progressEvent.signal()
        }

        .progressLock.unlock()
        return value
    }

    // Selects a sample buffer for the luma decoder while preparing an unpublished picture.
    mtd selectLumaPlane(plane: u8)
    {
        .lumaTarget = plane == 0 ? .luma.storage() : plane == 1 ? .cb.storage() : .cr.storage()
    }

    // Returns the address of the luma sample at `x`, `y` of the coded plane.
    #[Swag.Inline]
    mtd pixLuma(x, y: s32)->[*] u8 => unwrap .lumaTarget + cast(u64, (y + FramePadding)) * .strideLuma + cast(u64, (x + FramePadding))

    // Returns the address of one chroma sample; `plane` selects Cb or Cr.
    #[Swag.Inline]
    mtd pixChroma(plane: u32, x, y: s32)->[*] u8
    {
        let base: [*] u8 = plane == 0 ? .cb.storage() : .cr.storage()
        return base + cast(u64, (y + FramePadding)) * .strideChroma + cast(u64, (x + FramePadding))
    }

    // Returns the address of the sample at `x`, `y` of one colour plane, luma being plane zero.
    //
    // A 4:4:4 picture codes its colour planes exactly as luma, so the prediction, transform and
    // filter paths address a plane through this rather than through the luma or chroma accessor.
    #[Swag.Inline]
    mtd pixPlane(plane: u32, x, y: s32)->[*] u8
    {
        if plane == 0
        {
            return .pixLuma(x, y)
        }

        return .pixChroma(plane - 1, x, y)
    }

    // Returns the row pitch of one colour plane, luma being plane zero.
    #[Swag.Inline]
    mtd const planeStride(plane: u32)->u64 => plane == 0 ? .strideLuma : .strideChroma

    // Reports whether the frame is referenced by upcoming pictures.
    mtd const isReference()->bool => .isShortTerm or .isLongTerm

    // Returns co-located motion for the raster 4x4 block `blockIndex` of macroblock `mbIndex`.
    //
    // Both indices come from the caller, which walks a macroblock and knows them; recovering the
    // macroblock from the block took an integer division and a modulo on every direct block.
    mtd const colMotion(mbIndex, blockIndex: u64)->ColMotion
    {
        if .colUniform[mbIndex] != 0
        {
            return ColMotion{
                [.colMbMv[mbIndex * 2], .colMbMv[mbIndex * 2 + 1]],
                .colMbRef[mbIndex],
                .colMbPoc[mbIndex],
                .colMbShort[mbIndex] != 0}
        }

        return ColMotion{
            [.colMv[blockIndex * 2], .colMv[blockIndex * 2 + 1]],
            .colRef[blockIndex],
            .colPoc[blockIndex],
            .colShort[blockIndex] != 0}
    }

    // Converts the visible window of the frame into a bottom-up RGB8 image, with the
    // limited-range BT.601 arithmetic every decoder of this module uses.
    mtd toRgb(target: *Pixel.Image, width, height, cropLeft, cropTop: s32)
    {
        .view(width, height, cropLeft, cropTop).convertToRgb(target)
    }

    // Describes the visible window of the picture without copying it.
    //
    // A crop is stated in chroma units, so its offsets are a whole number of chroma samples and
    // the chroma planes are addressed at the shifted luma coordinates.
    mtd view(width, height, cropLeft, cropTop: s32)->Pixel.YuvPlanarView
    {
        Swag.assert(.monochrome or (((cropLeft >> .chromaShift) << .chromaShift) == cropLeft and ((cropTop >> .chromaShiftY) << .chromaShiftY) == cropTop))
        let blue = .pixChroma(0, cropLeft >> .chromaShift, cropTop >> .chromaShiftY)
        return {
            luma: .pixLuma(cropLeft, cropTop),
            chromaB: blue,
            chromaR: .monochrome ? blue : .pixChroma(1, cropLeft >> .chromaShift, cropTop >> .chromaShiftY),
            lumaStride: .strideLuma,
            chromaStride: .strideChroma,
            width: width,
            height: height,
            chromaShift: .chromaShift,
            matrix: .matrix,
            studioRange: .studioRange,
            fullHeightChroma: .chromaShift != .chromaShiftY}
    }

    // Copies the visible window of the frame into tightly packed planes.
    //
    // The samples leave exactly as the codec reconstructed them: this is the whole point of the
    // planar output, which exists so nothing converts a picture to RGB on the processor.
    mtd copyPlanes(target: *PlanarFrame, width, height, cropLeft, cropTop: s32)
    {
        target.resize(width, height, .chromaShift, fullHeightChroma: .chromaShift != .chromaShiftY)
        target.matrix      = .matrix
        target.studioRange = .studioRange

        var destination = target.luma.storage()
        for y in height
        {
            Memory.copy(destination, .pixLuma(cropLeft, cropTop + y), cast(u64, width))
            destination += cast(u64, target.strideLuma)
        }

        if .monochrome
        {
            Memory.set(target.chromaB.storage(), 128, target.chromaB.count)
            Memory.set(target.chromaR.storage(), 128, target.chromaR.count)
            return
        }

        let chromaWidth  = cast(u64, target.strideChroma)
        let chromaRows   = target.chromaHeight()
        let chromaLeft   = cropLeft >> .chromaShift
        let chromaTop    = cropTop >> .chromaShiftY
        var destinationB = target.chromaB.storage()
        var destinationR = target.chromaR.storage()
        for y in chromaRows
        {
            Memory.copy(destinationB, .pixChroma(0, chromaLeft, chromaTop + y), chromaWidth)
            Memory.copy(destinationR, .pixChroma(1, chromaLeft, chromaTop + y), chromaWidth)
            destinationB += chromaWidth
            destinationR += chromaWidth
        }
    }

    // Replicates the picture edges into the padding so motion compensation can read there.
    mtd extendEdges()
    {
        let chromaMbWidth  = 16 >> .chromaShift
        let chromaMbHeight = 16 >> .chromaShiftY
        extendPlane(.luma.storage(), .strideLuma, .mbWidth * 16, .mbHeight * 16)
        if .monochrome
        {
            return
        }

        extendPlane(.cb.storage(), .strideChroma, .mbWidth * chromaMbWidth, .mbHeight * chromaMbHeight)
        extendPlane(.cr.storage(), .strideChroma, .mbWidth * chromaMbWidth, .mbHeight * chromaMbHeight)
    }

    // Replicates the left and right edges of one macroblock row, and the top padding with it
    // when that row is the first. A picture publishes a row only once this ran on it, so a
    // later picture predicting from the row reads replicated samples and not stale ones.
    mtd extendRowEdges(mbRow: s32)
    {
        let chromaMbWidth  = 16 >> .chromaShift
        let chromaMbHeight = 16 >> .chromaShiftY
        extendPlaneRows(.luma.storage(), .strideLuma, .mbWidth * 16, mbRow * 16, 16)
        if mbRow == 0
        {
            extendPlaneTop(.luma.storage(), .strideLuma)
        }

        if .monochrome
        {
            return
        }

        extendPlaneRows(.cb.storage(), .strideChroma, .mbWidth * chromaMbWidth, mbRow * chromaMbHeight, chromaMbHeight)
        extendPlaneRows(.cr.storage(), .strideChroma, .mbWidth * chromaMbWidth, mbRow * chromaMbHeight, chromaMbHeight)
        if mbRow == 0
        {
            extendPlaneTop(.cb.storage(), .strideChroma)
            extendPlaneTop(.cr.storage(), .strideChroma)
        }
    }

    // Replicates the bottom padding, which only the finished picture can produce.
    mtd extendBottomEdge()
    {
        let chromaMbHeight = 16 >> .chromaShiftY
        extendPlaneBottom(.luma.storage(), .strideLuma, .mbHeight * 16)
        if .monochrome
        {
            return
        }

        extendPlaneBottom(.cb.storage(), .strideChroma, .mbHeight * chromaMbHeight)
        extendPlaneBottom(.cr.storage(), .strideChroma, .mbHeight * chromaMbHeight)
    }
}

// Replicates the left and right edges of `count` rows starting at `first`.
private func extendPlaneRows(base: [*] u8, stride: u64, width, first, count: s32)
{
    let pad = cast(u64, FramePadding)
    var row = base + (pad + cast(u64, first)) * stride + pad
    for count
    {
        Memory.set(row - pad, row[0], pad)
        Memory.set(row + cast(u64, width), row[cast(u64, width) - 1], pad)
        row += stride
    }
}

// Copies the first row of a plane into the padding above it.
private func extendPlaneTop(base: [*] u8, stride: u64)
{
    let pad = cast(u64, FramePadding)
    let top = base + pad * stride
    for index in pad
    {
        Memory.copy(base + index * stride, top, stride)
    }
}

// Copies the last row of a plane into the padding below it.
private func extendPlaneBottom(base: [*] u8, stride: u64, height: s32)
{
    let pad    = cast(u64, FramePadding)
    let bottom = base + (pad + cast(u64, height) - 1) * stride
    for index in pad
    {
        Memory.copy(bottom + (index + 1) * stride, bottom, stride)
    }
}

// Replicates the edges of one plane into its padding border.
private func extendPlane(base: [*] u8, stride: u64, width, height: s32)
{
    let pad = cast(u64, FramePadding)
    var row = base + pad * stride + pad
    for height
    {
        Memory.set(row - pad, row[0], pad)
        Memory.set(row + cast(u64, width), row[cast(u64, width) - 1], pad)
        row += stride
    }

    let top    = base + pad * stride
    let bottom = base + (pad + cast(u64, height) - 1) * stride
    for index in pad
    {
        Memory.copy(base + index * stride, top, stride)
        Memory.copy(bottom + (index + 1) * stride, bottom, stride)
    }
}
