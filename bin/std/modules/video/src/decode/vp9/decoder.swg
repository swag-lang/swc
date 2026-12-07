//! Format: VP9 Profile 0 intra, show-existing and stationary inter frames.
//! Role: Owns decoded surfaces and refreshes the reference map in coded order.
//
#global namespace Vp9
#global internal

using Core, Core.Errors, Pixel

struct DecodedPicture
{
    info:    ReferencePicture
    surface: maybe *const PlanarFrame
}

impl DecodedPicture
{
    mtd const frame()->*const PlanarFrame => unwrap .surface
}

struct Decoder
{
    private
    {
        references:          ReferenceSlots
        contexts:            [4] StationaryProbabilities
        coefficientContexts: InterCoefficientSlots4
        workingCoefficients: CoefficientProbabilities
        coefficientMask:     u8
        frames:              [9] PlanarFrame     // Eight references plus one slot for publication.
        presentation:        DecodedPicture
        nextIndex:           u64
        matrix:              YuvMatrix = .Bt601
        studioRange:         bool      = true
    }
}

impl Decoder
{
    // Releases the references and decoded surfaces before starting at a new entry point.
    mtd reset()
    {
        .references = ReferenceSlots{}
        .resetFrameContexts()
        for ref frame in .frames
        {
            deref frame = PlanarFrame{}
        }

        .nextIndex = 0
    }

    // Decodes one coded frame and returns its presentation, if any.
    //
    // Use [[Vp9.indexPacket]] to split the packet and submit its coded frames in order. Each submission
    // publishes its refresh after decoding succeeds, including within a superframe. A failed
    // submission leaves the previous references and entropy contexts available.
    //
    // The picture borrows decoder storage until the next submission or reset. Keep the
    // decoder in place while using the presentation.
    mtd decodeFrame(bytes: [..] const u8)->maybe *const DecodedPicture fail
    {
        var bits   = BitReader{bytes: bytes}
        let header = try readFrameHeader(ref bits)
        if header.profile != 0
        {
            fail UnsupportedFormatError{"VP9 picture decoder only supports profile 0"}
        }

        if header.kind == .Inter and (header.lastSignBias or header.goldenSignBias or header.altSignBias)
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs zero reference sign biases"}
        }

        var info = try .references.resolve(ref header, .nextIndex)
        if header.kind == .ShowExisting
        {
            return .present(ref info)
        }

        if header.kind == .Inter
        {
            let reference = .references.pictures[header.lastReference]
            let frame     = ref .frames[reference.surface]
            if info.width != reference.width or info.height != reference.height
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs an unscaled reference"}
            }

            if frame.matrix != .matrix or frame.studioRange != .studioRange
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs unchanged color settings"}
            }

            let layout   = try readInterFrameLayout(ref bits, ref header, info.width)
            let tiles    = ref layout.tiles
            let index    = tiles.frameContextIndex
            let defaults = StationaryProbabilities{}
            let previous = header.errorResilient ? ref defaults : ref .contexts[index]
            let residual = tiles.quantization.lossless and (tiles.frameParallel or not tiles.refreshFrameContext)

            var reconstruction = LosslessInterResidual{source: residual ? frame : null,
                                                       coefficients: .coefficientModel(index, header.errorResilient)}
            defer
            {
                if reconstruction.blocks
                {
                    Memory.delete!{LosslessInterBlocks}(reconstruction.blocks)
                }
            }

            let probs = layout.switchableInterpolation ?
                        (try readStationaryPicture!{true}(bytes, ref info, tiles, layout.highPrecisionMotion, previous, ref reconstruction)) :
                        (try readStationaryPicture!{false}(bytes, ref info, tiles, layout.highPrecisionMotion, previous, ref reconstruction))
            info.surface = reference.surface
            let blocks = reconstruction.blocks
            if blocks and blocks.frame.width
            {
                info.surface = .freeSurface()
                .frames[info.surface] = #move blocks.frame
            }

            if header.errorResilient
            {
                .resetFrameContexts()
            }
            else if tiles.refreshFrameContext
            {
                .contexts[index] = probs
                if reconstruction.coefficients.changed
                {
                    .publishCoefficients(index)
                }
            }
        }
        else
        {
            let layout = try readIntraFrameLayout(ref bits, ref header)

            // Intra decoding uses context zero. Require a reset that initializes that context.
            if header.kind == .IntraOnly and
               not header.errorResilient and
               header.resetFrameContext != 3 and
               (header.resetFrameContext != 2 or layout.frameContextIndex)
            {
                fail UnsupportedFormatError{"VP9 intra-only decoding needs reset entropy context zero"}
            }

            var skipUpdates: [3] u8
            var coefficients = .coefficientModel(0, true)
            let forward      = layout.frameParallel and layout.refreshFrameContext
            let frame        = #move try decodeIntraPicture(bytes, ref layout, ref skipUpdates, forward ? ref coefficients : null)
            if header.kind == .Key or header.errorResilient or header.resetFrameContext == 3
            {
                .resetFrameContexts()
            }
            else
            {
                .contexts[0]     = StationaryProbabilities{}
                .coefficientMask &= ~1_u8
            }

            if forward and coefficients.changed
            {
                .publishCoefficients(0)
            }

            // Intra pictures adapt only coefficient probabilities after decoding.
            if layout.refreshFrameContext
            {
                for update, context in skipUpdates
                {
                    .contexts[0].skip[context] = applyProbabilityUpdate(.contexts[0].skip[context], update)
                }
            }

            .matrix      = frame.matrix
            .studioRange = frame.studioRange
            info.surface = .freeSurface()
            .frames[info.surface] = #move frame
        }

        .references.refresh(header.refreshFrameFlags, ref info)
        .nextIndex += 1
        return header.showFrame ? .present(ref info) : null
    }

    #[Swag.Inline]
    private mtd coefficientModel(index: u8, reset: bool)->InterCoefficientModel4
    {
        return InterCoefficientModel4{saved: reset ? null : ref .coefficientContexts,
                                      working: ref .workingCoefficients,
                                      slot: index,
                                      mask: .coefficientMask}
    }

    private mtd publishCoefficients(index: u8)
    {
        .coefficientContexts[index] = .workingCoefficients
        .coefficientMask |= 1_u8 << index
    }

    private mtd resetFrameContexts()
    {
        .coefficientMask = 0
        for ref context in .contexts
        {
            deref context = StationaryProbabilities{}
        }
    }

    private mtd present(info: *const ReferencePicture)->*const DecodedPicture
    {
        .presentation.info    = deref info
        .presentation.surface = ref .frames[info.surface]
        return ref .presentation
    }

    private mtd const freeSurface()->u8
    {
        for index in .frames.count where not .references.retainsSurface(cast(u8, index))
        {
            return cast(u8, index)
        }

        unreachable
    }
}
