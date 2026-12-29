//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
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
    refIdx:  s8
    poc:     s32
    isShort: bool
}

// Layout of the motion a reference macroblock exports to direct B prediction.
enum ColMotionKind: u8
{
    Blocks
    Uniform
    Intra
}

// One decoded picture: padded planes plus the reference and motion state the rest of the
// stream needs from it.
struct Frame
{
    // Samples take one byte at eight bits and two above. Strides count samples.
    luma:         Array!{u8}       // Padded luma plane.
    cb:           Array!{u8}       // Padded blue-difference plane.
    cr:           Array!{u8}       // Padded red-difference plane.
    lumaTarget:   maybe [*] u8     // Borrowed from one of the three owned planes.
    cbTarget:     maybe [*] u8     // First padded byte of the blue-difference samples.
    crTarget:     maybe [*] u8     // First padded byte of the red-difference samples.
    strideLuma:   u64
    strideChroma: u64
    mbWidth:      s32
    mbHeight:     s32
    matrix:       Pixel.YuvMatrix
    studioRange:  bool
    color:        FrameColor
    monochrome:   bool
    bitDepth:     u32 = 8

    // The visible part of the picture, in luma samples.
    width:    s32
    height:   s32
    cropLeft: s32
    cropTop:  s32

    // Shifts from horizontal and vertical luma coordinates to chroma coordinates.
    chromaShift:  s32
    chromaShiftY: s32

    // The rows prediction can read, vertical padding included: from `firstRow` until the end row
    // of each plane. A field has none of that padding, which replicates the rows of the frame.
    firstRow:     s32
    lumaEndRow:   s32
    chromaEndRow: s32

    // The two fields of a frame an interlaced stream coded, as pictures of half the height over
    // the same samples. Each one refers back to its frame, which owns everything they share.
    fields:        [2] maybe *Frame
    owner:         maybe *Frame
    structure:     u8          // The fields this picture covers: one, two, or both of them for a frame.
    codedAsFields: bool        // The fields, rather than the frame, hold the exported motion.
    serial:        s32         // Decode-order number of an interlaced frame, which names it as a reference; negative in a progressive stream.
    fieldPoc:      [2] s32     // Picture order count of each field.
    shortFields:   u8          // The fields marked as short-term references.
    longFields:    u8          // The fields marked as long-term references.
    longPicNum:    s32         // Recomputed for every field slice, like `picNum`.

    poc:                 s32     // Picture order count of the picture.
    frameNum:            u32
    isShortTerm:         bool
    isLongTerm:          bool
    isMissing:           bool     // Stands for a frame number the stream skipped: a reference without samples.
    hasLostOrder:        bool     // It was lost, and nobody knows its order count.
    longTermIdx:         s32
    frameNumWrap:        s32     // Recomputed for every slice against the current frame number.
    picNum:              s32
    heldByCaller:        u32     // The container still displays this frame; shared across pipeline lanes.
    reconstructionHolds: u32     // Parsed pictures still borrow this frame for reconstruction.
    parseProgress:       s32     // Final metadata rows, or the complete/failed picture state.

    // Reconstruction progress, in final macroblock rows. Prediction in a later picture waits on
    // it rather than on the whole picture, which is what lets consecutive pictures overlap.
    progressRows:    s32
    progressWaiters: u32
    progressLock:    Swag.Mutex
    progressChanged: Swag.Condition

    // Motion exported for co-located prediction in later B slices, one entry per 4x4 block:
    // the L0 motion when the block had one, its L1 motion otherwise.
    using motion: FrameMotion

    // Each separately coded colour plane has motion of its own. The one in use is in `motion`,
    // and the place it has here is empty.
    planeMotion: [3] FrameMotion
    motionPlane: u32
}

// The motion a picture exports to direct prediction.
struct FrameMotion
{
    colMv:    Array!{s16}     // Two components per block.
    colRef:   Array!{s8}      // Reference index, or -1 for an intra or unpredicted block.
    colPoc:   Array!{s32}     // What names the referenced picture, as `RefPic.key` does.
    colShort: Array!{u8}      // Whether the referenced frame was short-term.

    // A single partition exports its motion once. An intra macroblock has no reference.
    colKind:    Array!{ColMotionKind}
    colMbMv:    Array!{s16}
    colMbRef:   Array!{s8}
    colMbPoc:   Array!{s32}
    colMbShort: Array!{u8}
    mbField:    Array!{u8}     // Whether each macroblock of an interlaced frame was coded as part of a field.
}

impl FrameMotion
{
    // Makes room for a picture of `macroblocks` macroblocks.
    mtd resize(macroblocks: u64)
    {
        let blocks = macroblocks * 16
        .colMv.resize(blocks * 2)
        .colRef.resize(blocks)
        .colPoc.resize(blocks)
        .colShort.resize(blocks)
        .colKind.resize(macroblocks)
        .colMbMv.resize(macroblocks * 2)
        .colMbRef.resize(macroblocks)
        .colMbPoc.resize(macroblocks)
        .colMbShort.resize(macroblocks)
        .mbField.resize(macroblocks)
    }
}

// The values of `Frame.structure`.
const StructureTop    = 1_u8
const StructureBottom = 2_u8
const StructureFrame  = 3_u8

impl Frame
{
    mtd opDrop()
    {
        for field in .fields where field != null
        {
            Memory.delete(field)
        }
    }

    // Allocates or reuses a picture of macroblocks with the specified chroma layout.
    mtd prepare(mbWidth, mbHeight, chromaShift: s32, chromaShiftY = -1_s32, monochrome = false, bitDepth = 8_u32)
    {
        .mbWidth      = mbWidth
        .mbHeight     = mbHeight
        .chromaShift  = chromaShift
        .chromaShiftY = chromaShiftY < 0 ? chromaShift : chromaShiftY
        .bitDepth     = bitDepth

        let sampleSize = .sampleSize()
        .strideLuma   = spreadStride(sampleSize * cast(u64, (mbWidth * 16 + FramePadding * 2))) / sampleSize
        .strideChroma = spreadStride(sampleSize * cast(u64, (mbWidth * (16 >> chromaShift) + FramePadding * 2))) / sampleSize

        let lumaSize     = sampleSize * .strideLuma * cast(u64, (mbHeight * 16 + FramePadding * 2))
        let chromaSize   = sampleSize * .strideChroma * cast(u64, (mbHeight * (16 >> .chromaShiftY) + FramePadding * 2))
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

        .lumaTarget   = .luma.storage()
        .cbTarget     = .cb.storage()
        .crTarget     = .cr.storage()
        .firstRow     = -FramePadding
        .lumaEndRow   = mbHeight * 16 + FramePadding
        .chromaEndRow = mbHeight * (16 >> .chromaShiftY) + FramePadding
        .structure    = StructureFrame
        .serial       = -1
        .prepareMotionExport()

        .isShortTerm  = false
        .isLongTerm   = false
        .isMissing    = false
        .hasLostOrder = false
        Atomic.exchange(ref .heldByCaller, 0)
        Atomic.exchange(ref .parseProgress, 0)
        Atomic.exchange(ref .progressRows, 0)
        Swag.assert(Atomic.get(ref .reconstructionHolds) == 0)
        Swag.assert(.progressWaiters == 0)
    }

    // Paints a prepared picture in middle gray, as intra blocks without detail would.
    mtd fillFlat()
    {
        let middle = 1_u32 << (.bitDepth - 1)
        for plane in [ref .luma, ref .cb, ref .cr]
        {
            if .bitDepth == 8
            {
                Memory.set(plane.storage(), cast(u8, middle), plane.count)
                continue
            }

            let samples = cast([*] u16, plane.storage())
            for index in plane.count / 2
            {
                samples[index] = cast(u16, middle)
            }
        }

        for ref kind in .colKind
        {
            deref kind = .Intra
        }
    }

    // Returns the bytes one sample takes.
    #[Swag.Inline]
    mtd const sampleSize()->u64 => .bitDepth > 8 ? 2_u64 : 1_u64

    // Lays the two fields of an interlaced frame over the samples [[prepare]] just allocated.
    mtd prepareFields()
    {
        .shortFields   = 0
        .longFields    = 0
        .codedAsFields = false
        for parity in 2_u64
        {
            if not .fields[parity]
            {
                .fields[parity] = Memory.new!{Frame}()
            }

            let field = unwrap .fields[parity]
            field.owner        = me
            field.structure    = parity == 0 ? StructureTop : StructureBottom
            field.mbWidth      = .mbWidth
            field.mbHeight     = .mbHeight / 2
            field.chromaShift  = .chromaShift
            field.chromaShiftY = .chromaShiftY
            field.monochrome   = .monochrome
            field.bitDepth     = .bitDepth
            field.strideLuma   = .strideLuma * 2
            field.strideChroma = .strideChroma * 2
            field.lumaTarget   = .fieldTarget(unwrap .lumaTarget, .strideLuma, parity)
            field.cbTarget     = .fieldTarget(unwrap .cbTarget, .strideChroma, parity)
            field.crTarget     = .monochrome ? field.cbTarget : .fieldTarget(unwrap .crTarget, .strideChroma, parity)
            field.firstRow     = 0
            field.lumaEndRow   = field.mbHeight * 16
            field.chromaEndRow = field.mbHeight * (16 >> .chromaShiftY)
            field.prepareMotionExport()
        }
    }

    // Returns where the plane of one field starts inside the plane of its frame at `target`.
    //
    // Row `y` of a field is row `2 * y + parity` of the frame. The accessors skip the vertical
    // padding in rows of the picture they address, which are twice as long in a field, so its plane
    // starts that much earlier.
    private mtd const fieldTarget(target: [*] u8, stride, parity: u64)->[*] u8
    {
        return target - (cast(u64, FramePadding) - parity) * .sampleSize() * stride
    }

    // Returns the frame that owns the samples and the progress of this picture.
    mtd frame()->*Frame => .owner orelse me

    // Sizes the motion this picture exports to direct prediction.
    private mtd prepareMotionExport()
    {
        let macroblocks = cast(u64, .mbWidth) * cast(u64, .mbHeight)
        if .colKind.count != macroblocks
        {
            .motion.resize(macroblocks)
        }
    }

    // Applies the colours signalled by the sequence set and by the `messages` in force.
    mtd setColorSignal(sps: *const Sps, messages: *const ColorMessages)
    {
        .color = {range: not sps.hasVideoSignal ? .Unspecified : sps.fullRange ? .Full : .Limited,
                  primaries: sps.colorPrimaries,
                  transfer: sps.transferCharacteristics,
                  matrix: sps.matrixCoefficients,
                  chromaLocation: sps.chromaLocation}
        messages.apply(ref .color)
        .studioRange = not sps.fullRange
        switch sps.matrixCoefficients
        {
        case 1:     .matrix = .Bt709
        case 9, 10: .matrix = .Bt2020
        case 0:     .matrix = sps.chromaFormat == 3 ? .Identity : .Bt601
        default:    .matrix = .Bt601
        }
    }

    // Applies the cropping of the sequence set.
    mtd setWindow(sps: *const Sps)
    {
        .width    = sps.width()
        .height   = sps.height()
        .cropLeft = sps.cropLeft
        .cropTop  = sps.cropTop
    }

    // Reports whether a picture can predict from this one: both have the same planes.
    mtd const hasLayoutOf(other: *const Frame)->bool
    {
        return .mbWidth == other.mbWidth and
               .mbHeight == other.mbHeight and
               .chromaShift == other.chromaShift and
               .chromaShiftY == other.chromaShiftY and
               .monochrome == other.monochrome and
               .bitDepth == other.bitDepth
    }

    // Returns the progress value that covers the whole picture, padding included.
    #[Swag.Inline]
    mtd const progressComplete()->s32 => .mbHeight + 1

    // Publishes reconstruction progress and releases everything waiting for less than it.
    mtd publishProgress(rows: s32) => .publishRows(ref .progressRows, rows)

    // Publishes a prefix of immutable co-located motion rows.
    mtd publishParsedRows(rows: s32) => .publishRows(ref .parseProgress, rows)

    #[Swag.Inline]
    private mtd publishRows(progress: *s32, rows: s32)
    {
        .progressLock.lock()
        Atomic.exchange(progress, rows)

        // Every macroblock row publishes, and with a picture per decoder lane that is thousands
        // of signals a second on a stream nobody is waiting on. Only pay for the wake-up when a
        // waiter registered itself.
        if .progressWaiters
        {
            .progressChanged.wakeAll()
        }

        .progressLock.unlock()
    }

    // Waits until the first `rows` macroblock rows are final, and returns the progress it
    // observed, which is [[FrameProgressFailed]] when the picture will never produce them.
    //
    // Metadata and pixels share one condition. Each waiter checks its own counter
    // under the lock, and the condition releases that lock when it begins waiting.
    mtd awaitProgress(rows: s32)->s32 => .awaitRows(ref .progressRows, rows)

    // Waits for co-located metadata. [[progressComplete]] also waits for final picture validation.
    mtd awaitParsedRows(rows: s32)->s32 => .awaitRows(ref .parseProgress, rows)

    #[Swag.Inline]
    private mtd awaitRows(progress: *s32, rows: s32)->s32
    {
        var value = Atomic.get(progress)
        if value >= rows
        {
            return value
        }

        .progressLock.lock()
        .progressWaiters += 1
        for
        {
            value = Atomic.get(progress)
            if value >= rows or value == FrameProgressFailed
            {
                break
            }

            .progressChanged.wait(ref .progressLock)
        }

        .progressWaiters -= 1
        .progressLock.unlock()
        return value
    }

    // Selects a sample buffer for the luma decoder while preparing an unpublished picture.
    mtd selectLumaPlane(plane: u8)
    {
        .lumaTarget = plane == 0 ? .luma.storage() : plane == 1 ? .cb.storage() : .cr.storage()
    }

    // Makes one separately coded colour plane the luma of the frame, and of its fields.
    mtd selectPlane(plane: u32)
    {
        .selectLumaPlane(cast(u8, plane))
        .selectFrameMotion(plane)
        if .serial < 0
        {
            return
        }

        for parity in 2_u64
        {
            .fields[parity]!.lumaTarget = .fieldTarget(unwrap .lumaTarget, .strideLuma, parity)
        }
    }

    // Selects the motion that one separately coded colour plane of the frame and its fields exports.
    mtd selectFrameMotion(plane: u32)
    {
        .selectMotionPlane(plane)
        if .serial < 0
        {
            return
        }

        for parity in 2_u64
        {
            .fields[parity]!.selectMotionPlane(plane)
        }
    }

    // Selects the exported motion of one separately coded colour plane.
    private mtd selectMotionPlane(plane: u32)
    {
        if plane == .motionPlane
        {
            return
        }

        Core.swap(ref .motion, ref .planeMotion[.motionPlane])
        Core.swap(ref .motion, ref .planeMotion[plane])
        .motionPlane = plane
        .motion.resize(cast(u64, .mbWidth) * cast(u64, .mbHeight))
    }

    // Returns the address of the luma sample at `x`, `y` of the coded plane.
    #[Swag.Inline]
    mtd pixLuma(x, y: s32)->[*] u8 => unwrap .lumaTarget + cast(u64, (y + FramePadding)) * .strideLuma + cast(u64, (x + FramePadding))

    // Returns the address of one chroma sample; `plane` selects Cb or Cr.
    #[Swag.Inline]
    mtd pixChroma(plane: u32, x, y: s32)->[*] u8
    {
        let base: [*] u8 = plane == 0 ? unwrap .cbTarget : unwrap .crTarget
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

    // Returns the address of a luma sample of a picture whose samples are of type `T`.
    #[Swag.Inline]
    mtd lumaAt!{T}(x, y: s32)->[*] T => cast([*] T, unwrap .lumaTarget) + cast(u64, (y + FramePadding)) * .strideLuma + cast(u64, (x + FramePadding))

    // Returns the address of a chroma sample of type `T`; `plane` selects Cb or Cr.
    #[Swag.Inline]
    mtd chromaAt!{T}(plane: u32, x, y: s32)->[*] T
    {
        let base = cast([*] T, plane == 0 ? unwrap .cbTarget : unwrap .crTarget)
        return base + cast(u64, (y + FramePadding)) * .strideChroma + cast(u64, (x + FramePadding))
    }

    // Returns the address of a sample of type `T` in one colour plane, luma being plane zero.
    #[Swag.Inline]
    mtd planeAt!{T}(plane: u32, x, y: s32)->[*] T
    {
        if plane == 0
        {
            return .lumaAt!{T}(x, y)
        }

        return .chromaAt!{T}(plane - 1, x, y)
    }

    // The padded rows of one plane of the size of luma, luma being plane zero, from the first sample
    // of row `firstRow`: what motion compensation reads of a reference.
    #[Swag.Inline]
    mtd const lumaRows!{T}(plane: u32)->[..] const T
    {
        let target = plane == 0 ? unwrap .lumaTarget : plane == 1 ? unwrap .cbTarget : unwrap .crTarget
        return .paddedRows!{T}(target, .planeStride(plane), .mbWidth * 16, .lumaEndRow)
    }

    // The same rows of a subsampled colour plane; `plane` selects Cb or Cr.
    #[Swag.Inline]
    mtd const chromaRows!{T}(plane: u32)->[..] const T
    {
        let target = plane == 0 ? unwrap .cbTarget : unwrap .crTarget
        return .paddedRows!{T}(target, .strideChroma, .mbWidth * 8, .chromaEndRow)
    }

    #[Swag.Inline]
    private mtd const paddedRows!{T}(target: [*] u8, stride: u64, width, endRow: s32)->[..] const T
    {
        let first = cast([*] const T, target) + cast(u64, (.firstRow + FramePadding)) * stride
        return first[0 until cast(u64, (endRow - .firstRow - 1)) * stride + cast(u64, (width + FramePadding * 2))]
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
        let kind = .colKind[mbIndex]
        if kind == .Intra
        {
            return ColMotion{[0, 0], -1, 0, false}
        }

        if kind == .Uniform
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
    mtd toRgb(target: *Pixel.Image)
    {
        if .bitDepth > 8
        {
            var planes: PlanarFrame
            .copyPlanes(ref planes)
            planes.view().convertToRgb(target)
            return
        }

        .view(.width, .height, .cropLeft, .cropTop).convertToRgb(target)
    }

    // Describes the visible window of an 8-bit picture without copying it.
    //
    // A crop is stated in chroma units, so its offsets are a whole number of chroma samples and
    // the chroma planes are addressed at the shifted luma coordinates.
    mtd view(width, height, cropLeft, cropTop: s32)->Pixel.YuvPlanarView
    {
        Swag.assert(.bitDepth == 8)
        Swag.assert(.monochrome or (((cropLeft >> .chromaShift) << .chromaShift) == cropLeft and ((cropTop >> .chromaShiftY) << .chromaShiftY) == cropTop))
        let chromaWidth  = (width + (1 << .chromaShift) - 1) >> .chromaShift
        let chromaHeight = (height + (1 << .chromaShiftY) - 1) >> .chromaShiftY
        let blue         = .pixChroma(0, cropLeft >> .chromaShift, cropTop >> .chromaShiftY)
        let red          = .monochrome ? blue : .pixChroma(1, cropLeft >> .chromaShift, cropTop >> .chromaShiftY)
        return {
            luma: planeSamples(Swag.makeSlice(.pixLuma(cropLeft, cropTop), .strideLuma * cast(u64, height)), .strideLuma, width, height),
            chromaB: planeSamples(Swag.makeSlice(blue, .strideChroma * cast(u64, chromaHeight)), .strideChroma, chromaWidth, chromaHeight),
            chromaR: planeSamples(Swag.makeSlice(red, .strideChroma * cast(u64, chromaHeight)), .strideChroma, chromaWidth, chromaHeight),
            lumaStride: .strideLuma,
            chromaStride: .strideChroma,
            width: width,
            height: height,
            chromaShift: .chromaShift,
            matrix: .matrix,
            studioRange: .studioRange,
            fullHeightChroma: .chromaShift != .chromaShiftY}
    }

    // Returns the order in which the fields are shown, which their picture order counts give.
    mtd const fieldOrder()->FieldOrder
    {
        if .serial < 0
        {
            return .Progressive
        }

        if .fieldPoc[0] == .fieldPoc[1]
        {
            return .Unspecified
        }

        return .fieldPoc[0] < .fieldPoc[1] ? .TopFirst : .BottomFirst
    }

    // Copies the visible window of the frame into tightly packed planes.
    //
    // Bytes leave exactly as the codec reconstructed them: this is the whole point of the planar
    // output, which exists so nothing converts a picture to RGB on the processor. Deeper samples
    // are rounded to eight bits.
    mtd copyPlanes(target: *PlanarFrame)
    {
        target.resize(.width, .height, .chromaShift, fullHeightChroma: .chromaShift != .chromaShiftY)
        target.matrix      = .matrix
        target.studioRange = .studioRange
        target.fieldOrder  = .fieldOrder()
        if .bitDepth > 8
        {
            .copyWindow!{u16}(target)
        }
        else
        {
            .copyWindow!{u8}(target)
        }
    }

    // Copies the visible window of the frame with every bit of its samples.
    mtd copyDeep(target: *DeepFrame)
        where ends target.alpha
        where ends target.chromaB
        where ends target.chromaR
        where ends target.luma
    {
        target.resize(.width, .height, .chromaShift, .chromaShift != .chromaShiftY, .bitDepth, .bitDepth)
        target.matrix      = .matrix
        target.studioRange = .studioRange
        target.fieldOrder  = .fieldOrder()
        if .bitDepth > 8
        {
            .copyDeepWindow!{u16}(target)
        }
        else
        {
            .copyDeepWindow!{u8}(target)
        }
    }

    private mtd copyDeepWindow!{T}(target: *DeepFrame)
    {
        copyDeepPlane!{T}(target.luma.toSlice(), target.strideLuma, Swag.makeSlice(.lumaAt!{T}(.cropLeft, .cropTop), .strideLuma * cast(u64, .height)), .strideLuma, target.strideLuma, cast(u64, .height))
        if .monochrome
        {
            target.clearChroma()
            return
        }

        let left  = .cropLeft >> .chromaShift
        let top   = .cropTop >> .chromaShiftY
        let width = target.strideChroma
        let rows  = cast(u64, target.chromaHeight())
        copyDeepPlane!{T}(target.chromaB.toSlice(), width, Swag.makeSlice(.chromaAt!{T}(0, left, top), .strideChroma * rows), .strideChroma, width, rows)
        copyDeepPlane!{T}(target.chromaR.toSlice(), width, Swag.makeSlice(.chromaAt!{T}(1, left, top), .strideChroma * rows), .strideChroma, width, rows)
    }

    private mtd copyWindow!{T}(target: *PlanarFrame)
    {
        var destination = target.luma.storage()
        for y in .height
        {
            copySamples!{T}(destination, .lumaAt!{T}(.cropLeft, .cropTop + y), cast(u64, .width), .bitDepth)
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
        let chromaLeft   = .cropLeft >> .chromaShift
        let chromaTop    = .cropTop >> .chromaShiftY
        var destinationB = target.chromaB.storage()
        var destinationR = target.chromaR.storage()
        for y in chromaRows
        {
            copySamples!{T}(destinationB, .chromaAt!{T}(0, chromaLeft, chromaTop + y), chromaWidth, .bitDepth)
            copySamples!{T}(destinationR, .chromaAt!{T}(1, chromaLeft, chromaTop + y), chromaWidth, .bitDepth)
            destinationB += chromaWidth
            destinationR += chromaWidth
        }
    }

    // Replicates the picture edges into the padding so motion compensation can read there.
    mtd extendEdges()
    {
        for row in .mbHeight
        {
            .extendRowEdges(row)
        }

        .extendBottomEdge()
    }

    // Replicates the left and right edges of a field, for the field that follows it in the same
    // frame. The vertical padding belongs to the frame, which writes it once it is complete.
    mtd extendFieldSides()
    {
        let sampleSize = .sampleSize()
        extendPlaneRows(unwrap .lumaTarget, .strideLuma, .mbWidth * 16, 0, .mbHeight * 16, sampleSize)
        if .monochrome
        {
            return
        }

        let chromaWidth  = .mbWidth * (16 >> .chromaShift)
        let chromaHeight = .mbHeight * (16 >> .chromaShiftY)
        extendPlaneRows(unwrap .cbTarget, .strideChroma, chromaWidth, 0, chromaHeight, sampleSize)
        extendPlaneRows(unwrap .crTarget, .strideChroma, chromaWidth, 0, chromaHeight, sampleSize)
    }

    // Shows the only field of a frame at full height, by giving its rows to the missing one too.
    //
    // Nothing predicts from the copy: the missing field is never marked for reference.
    mtd repeatField(field: *Frame)
    {
        if .bitDepth > 8
        {
            .repeatFieldRows!{u16}(field)
        }
        else
        {
            .repeatFieldRows!{u8}(field)
        }
    }

    private mtd repeatFieldRows!{T}(field: *Frame)
    {
        let missing = unwrap .fields[2 - cast(u64, field.structure)]
        let width   = cast(u64, .mbWidth) * 16
        for y in field.mbHeight * 16
        {
            Memory.copy(missing.lumaAt!{T}(0, y), field.lumaAt!{T}(0, y), width * #sizeof(T))
        }

        if .monochrome
        {
            return
        }

        let chromaWidth = width >> cast(u32, .chromaShift)
        for y in field.mbHeight * (16 >> .chromaShiftY)
        {
            for plane in 2_u32
            {
                Memory.copy(missing.chromaAt!{T}(plane, 0, y), field.chromaAt!{T}(plane, 0, y), chromaWidth * #sizeof(T))
            }
        }
    }

    // Replicates the left and right edges of one macroblock row, and the top padding with it
    // when that row is the first. A picture publishes a row only once this ran on it, so a
    // later picture predicting from the row reads replicated samples and not stale ones.
    mtd extendRowEdges(mbRow: s32)
    {
        let chromaMbWidth  = 16 >> .chromaShift
        let chromaMbHeight = 16 >> .chromaShiftY
        let sampleSize     = .sampleSize()
        extendPlaneRows(.luma.storage(), .strideLuma, .mbWidth * 16, mbRow * 16, 16, sampleSize)
        if mbRow == 0
        {
            extendPlaneTop(.luma.storage(), .strideLuma * sampleSize)
        }

        if .monochrome
        {
            return
        }

        extendPlaneRows(.cb.storage(), .strideChroma, .mbWidth * chromaMbWidth, mbRow * chromaMbHeight, chromaMbHeight, sampleSize)
        extendPlaneRows(.cr.storage(), .strideChroma, .mbWidth * chromaMbWidth, mbRow * chromaMbHeight, chromaMbHeight, sampleSize)
        if mbRow == 0
        {
            extendPlaneTop(.cb.storage(), .strideChroma * sampleSize)
            extendPlaneTop(.cr.storage(), .strideChroma * sampleSize)
        }
    }

    // Replicates the bottom padding, which only the finished picture can produce.
    mtd extendBottomEdge()
    {
        let chromaMbHeight = 16 >> .chromaShiftY
        let sampleSize     = .sampleSize()
        extendPlaneBottom(.luma.storage(), .strideLuma * sampleSize, .mbHeight * 16)
        if .monochrome
        {
            return
        }

        extendPlaneBottom(.cb.storage(), .strideChroma * sampleSize, .mbHeight * chromaMbHeight)
        extendPlaneBottom(.cr.storage(), .strideChroma * sampleSize, .mbHeight * chromaMbHeight)
    }
}

// Copies one row of samples, rounding those deeper than a byte to eight bits.
#[Swag.Inline]
private func copySamples!{T}(destination: [*] u8, source: [*] const T, width: u64, bitDepth: u32)
{
    #static if T == u8
    {
        Memory.copy(destination, source, width)
    }
    else
    {
        let shift  = bitDepth - 8
        let half   = 1_u16 << (shift - 1)
        var column = 0_u64
        while column + 16 <= width
        {
            let low  = cast #bit(Simd.S16x8, (Simd.load(source + column) + half) >> shift)
            let high = cast #bit(Simd.S16x8, (Simd.load(source + column + 8) + half) >> shift)
            Simd.store(destination + column, Simd.packUnsigned(low, high))
            column += 16
        }

        while column < width
        {
            destination[column] = cast(u8, min((source[column] + half) >> shift, 255_u16))
            column += 1
        }
    }
}

// Replicates the left and right edges of `count` rows starting at `first`.
private func extendPlaneRows(base: [*] u8, stride: u64, width, first, count: s32, sampleSize: u64)
{
    if sampleSize == 1
    {
        extendSampleRows!{u8}(base, stride, width, first, count)
    }
    else
    {
        extendSampleRows!{u16}(cast([*] u16, base), stride, width, first, count)
    }
}

#[Swag.Inline]
private func extendSampleRows!{T}(base: [*] T, stride: u64, width, first, count: s32)
{
    let pad = cast(u64, FramePadding)
    var row = base + (pad + cast(u64, first)) * stride + pad
    for _ in count
    {
        fillSamples!{T}(row - pad, row[0], pad)
        fillSamples!{T}(row + cast(u64, width), row[cast(u64, width) - 1], pad)
        row += stride
    }
}

#[Swag.Inline]
private func fillSamples!{T}(destination: [*] T, value: T, count: u64)
{
    #static if T == u8
    {
        Memory.set(destination, value, count)
    }
    else
    {
        for index in count
        {
            destination[index] = value
        }
    }
}

// Copies the first row of a plane, `stride` bytes long, into the padding above it.
private func extendPlaneTop(base: [*] u8, stride: u64)
{
    let pad = cast(u64, FramePadding)
    let top = base + pad * stride
    for index in pad
    {
        Memory.copy(base + index * stride, top, stride)
    }
}

// Copies the last row of a plane, `stride` bytes long, into the padding below it.
private func extendPlaneBottom(base: [*] u8, stride: u64, height: s32)
{
    let pad    = cast(u64, FramePadding)
    let bottom = base + (pad + cast(u64, height) - 1) * stride
    for index in pad
    {
        Memory.copy(bottom + (index + 1) * stride, bottom, stride)
    }
}

// The kernels of the decoder take slices. These make them from the address of a block of a plane or
// of scratch.

// The samples that a `width` by `height` block reaches, from its first one.
#[Swag.Inline]
func planeBlock!{T}(samples: [*] T, stride: u64, width, height: s32)->[..] T => samples[0 until blockSpan(stride, cast(u64, width), cast(u64, height))]

// The `area` in which the intra prediction of a `width` by `height` block works: the block
// with the row above it and the column left of it.
#[Swag.Inline]
func intraArea!{T}(dst: [*] T, stride, width, height: u64)->[..] T => (dst - stride - 1)[0 until blockSpan(stride, width + 1, height + 1)]

// The 4x4 prediction of a plane given by address, for a picture of another format.
#[Swag.Inline]
func intraPredict4x4(mode: u32, dst: [*] u8, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool)
{
    intraPredict4x4(mode, intraArea(dst, stride, 4, 4), stride, hasLeft, hasTop, hasTopLeft, hasTopRight)
}

// The samples that the filter of a deep luma edge reads; `pix` is the first sample past the edge.
#[Swag.Inline]
func deepLumaEdge!{Vertical: bool}(pix: [*] u16, stride: u64)->[..] u16
{
    #static if Vertical
    {
        return (pix - 4)[0 until blockSpan(stride, 8, 16)]
    }
    else
    {
        return (pix - 4 * stride)[0 until blockSpan(stride, 16, 8)]
    }
}

// The same for a subsampled colour edge of `Lines` lines. A vertical one loads eight samples a line.
#[Swag.Inline]
func deepChromaEdge!{Vertical: bool, Lines: u64}(pix: [*] u16, stride: u64)->[..] u16
{
    #static if Vertical
    {
        return (pix - 2)[0 until blockSpan(stride, 8, Lines)]
    }
    else
    {
        return (pix - 2 * stride)[0 until blockSpan(stride, Lines, 4)]
    }
}
