#global #[Swag.StrictSafety]
#global internal

using Core, Pixel

// Returns the primaries of a high dynamic range picture. One that names none has those of BT.2020.
func sourcePrimaries(code: u8)->ColorPrimaries fail => try ColorPrimaries.fromCicp(code == 2 ? 9 : code)

impl DisplayOutput
{
    // Takes the next picture. Returns whether its samples follow a high dynamic range curve, so that the
    // eight-bit forms come from `show` or `showImage` once `deep` holds them.
    mtd begin(color: *const FrameColor)->bool
    {
        .color = deref color
        .color.complete(ref .declared)
        return .color.isHighDynamicRange()
    }

    // Completes a picture that was copied at its own depth.
    mtd const describe(frame: *DeepFrame)
    {
        frame.color = .color
        if not .color.isHighDynamicRange()
        {
            return
        }

        // Eight-bit defaults for older pictures do not fit these.
        switch .color.matrix
        {
        case 0:        frame.matrix = frame.chromaShift ? .Bt2020 : .Identity
        case 1:        frame.matrix = .Bt709
        case 2, 9, 10: frame.matrix = .Bt2020
        case 5, 6:     frame.matrix = .Bt601
        }

        if .color.range != .Unspecified
        {
            frame.studioRange = .color.range == .Limited
        }
    }
}
