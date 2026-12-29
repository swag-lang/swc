//! Format: Eight-bit output of high dynamic range pictures.
//! Supported: PQ and HLG samples of any depth, shown as sRGB with a diffuse white of 203 candelas per square meter.
//! Not supported: Tone mapping. Brighter light and colors outside sRGB are clipped.
//! Role: This file gives the deep samples of a picture the colors its stream declares, and hands them to the conversion of Pixel.
//
#global internal

using Core, Core.Errors, Pixel

// Returns the primaries of a high dynamic range picture. One that names none has those of BT.2020.
func sourcePrimaries(code: u8)->ColorPrimaries fail => try ColorPrimaries.fromCicp(code == 2 ? 9 : code)

// Gives the pictures of one stream to its reader, in the eight-bit form of a player or at their own depth.
#[Swag.NoCopy]
struct DisplayOutput
{
    declared:  FrameColor      // What the container states.
    color:     FrameColor      // What is known about the picture that `begin` announced.
    deep:      DeepFrame       // Receives the samples of a picture to convert.
    planes:    PlanarFrame     // Keeps the storage of a picture converted to packed colors.
    converter: HdrDisplay
}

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

    // Converts the picture of `deep` to green, blue and red planes of sRGB.
    mtd show(target: *PlanarFrame) fail
        where ends .converter
        where ends target
        where lends target
        where ends .converter
    {
        .describe(ref .deep)

        // A picture with rare primaries still plays, as if they were those of BT.2020.
        let primaries = catch sourcePrimaries(.color.primaries) orelse try ColorPrimaries.fromCicp(9)
        let view      = .deep.hdrViewIn(primaries)
        target.resize(view.width, view.height, chromaShift: 0)
        target.matrix      = .Identity
        target.studioRange = false
        target.color       = .color
        target.fieldOrder  = .deep.fieldOrder
        try .converter.convertToPlanes(ref view, target.chromaR.toSlice(), target.luma.toSlice(), target.chromaB.toSlice(), target.strideLuma)
    }

    mtd showImage(target: *Image) fail
        where ends .converter
        where ends target
        where ends .planes
        where lends target
        where lends me
    {
        try .show(ref .planes)
        .planes.view().convertToRgb(target)
    }
}
