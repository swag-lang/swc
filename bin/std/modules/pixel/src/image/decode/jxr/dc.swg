//! DC coefficient prediction shared by JPEG XR macroblock packets.
#global namespace Jxr

using Swag, Core

internal enum DcPrediction: u8
{
    Left
    Above
    Average
    None
}

internal func dcPredictor(left, above, diagonal: const *[16] s64, model: ColorModel, x, y: u64)->DcPrediction
{
    if not y
    {
        return x ? .Left : .None
    }

    if not x
    {
        return .Above
    }

    var vertical   = Math.abs(diagonal[][0] - above[][0])
    var horizontal = Math.abs(diagonal[][0] - left[][0])
    if model != .Gray and model != .Channels
    {
        let weight = model == .Yuv420 ? 8_s64 : (model == .Yuv422 ? 4_s64 : 2_s64)
        vertical   = vertical * weight + Math.abs(diagonal[][1] - above[][1]) + Math.abs(diagonal[][2] - above[][2])
        horizontal = horizontal * weight + Math.abs(diagonal[][1] - left[][1]) + Math.abs(diagonal[][2] - left[][2])
    }

    if horizontal * 4 < vertical
    {
        return .Above
    }

    return vertical * 4 < horizontal ? .Left : .Average
}

internal func applyDcPrediction(output: *[16] s64, left, above: const *[16] s64, prediction: DcPrediction, plane: const *PlaneHeader)
{
    for component in retainedChannels(plane)
    {
        let round = component and (plane.model == .Yuv420 or plane.model == .Yuv422) ? 1_s64 : 0_s64
        switch prediction
        {
        case .Left:    output[][component] += left[][component]
        case .Above:   output[][component] += above[][component]
        case .Average: output[][component] += (left[][component] + above[][component] + round) >> 1
        case .None:    return
        }
    }
}
