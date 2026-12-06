//! Format: VP9 Profile 0 intra, show-existing and stationary inter frames.
//! Role: Owns decoded surfaces and refreshes the reference map in coded order.
//
#global namespace Vp9
#global internal

using Core.Errors, Pixel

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
        references:   ReferenceSlots
        contexts:     [4] StationaryProbabilities
        frames:       [9] PlanarFrame     // Eight references plus one slot for publication.
        presentation: DecodedPicture
        nextIndex:    u64
        matrix:       YuvMatrix = .Bt601
        studioRange:  bool      = true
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

            let layout = try readInterFrameLayout(ref bits, ref header, info.width)
            info.surface = reference.surface
            if header.errorResilient and layout.tiles.quantization.lossless
            {
                let reconstructed = #move try decodeLosslessInterPicture(bytes,
                                                                         ref info,
                                                                         ref layout.tiles,
                                                                         layout.highPrecisionMotion,
                                                                         layout.switchableInterpolation,
                                                                         frame)
                if reconstructed.width
                {
                    info.surface = .freeSurface()
                    .frames[info.surface] = #move reconstructed
                }

                .resetFrameContexts()
            }
            else
            {
                let defaults = StationaryProbabilities{}
                let previous = header.errorResilient ? ref defaults : ref .contexts[layout.tiles.frameContextIndex]
                let probs    = layout.switchableInterpolation ?
                               (try readStationaryPicture!{true}(bytes, ref info, ref layout.tiles, layout.highPrecisionMotion, previous)) :
                               (try readStationaryPicture!{false}(bytes, ref info, ref layout.tiles, layout.highPrecisionMotion, previous))
                if header.errorResilient
                {
                    .resetFrameContexts()
                }
                else if layout.tiles.refreshFrameContext
                {
                    .contexts[layout.tiles.frameContextIndex] = probs
                }
            }
        }
        else
        {
            let layout = try readIntraFrameLayout(ref bits, ref header)
            if header.kind == .IntraOnly and
               not header.errorResilient and
               header.resetFrameContext != 3 and
               (header.resetFrameContext != 2 or layout.frameContextIndex)
            {
                fail UnsupportedFormatError{"VP9 intra-only decoding needs reset entropy context zero"}
            }

            var skipUpdates: [3] u8
            let frame = #move try decodeIntraPicture(bytes, ref layout, ref skipUpdates)
            if header.kind == .Key or header.errorResilient or header.resetFrameContext == 3
            {
                .resetFrameContexts()
            }
            else
            {
                .contexts[0] = StationaryProbabilities{}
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

    private mtd resetFrameContexts()
    {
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
