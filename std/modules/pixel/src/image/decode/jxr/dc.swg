#global #[Swag.StrictSafety, Swag.NeverLocks]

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

internal func dcPredictor(left, above, diagonal: *const ([16] s64), model: ColorModel, x, y: u64)->DcPrediction
{
    if not y
    {
        return x ? .Left : .None
    }

    if not x
    {
        return .Above
    }

    var vertical   = Math.abs((deref diagonal)[0] - (deref above)[0])
    var horizontal = Math.abs((deref diagonal)[0] - (deref left)[0])
    if model != .Gray and model != .Channels
    {
        let weight = model == .Yuv420 ? 8_s64 : (model == .Yuv422 ? 4_s64 : 2_s64)
        vertical   = vertical * weight + Math.abs((deref diagonal)[1] - (deref above)[1]) + Math.abs((deref diagonal)[2] - (deref above)[2])
        horizontal = horizontal * weight + Math.abs((deref diagonal)[1] - (deref left)[1]) + Math.abs((deref diagonal)[2] - (deref left)[2])
    }

    if horizontal * 4 < vertical
    {
        return .Above
    }

    return vertical * 4 < horizontal ? .Left : .Average
}

internal func applyDcPrediction(output: *[16] s64, left, above: *const ([16] s64), prediction: DcPrediction, plane: *const PlaneHeader)
{
    for component in retainedChannels(plane)
    {
        let round = component and (plane.model == .Yuv420 or plane.model == .Yuv422) ? 1_s64 : 0_s64
        switch prediction
        {
        case .Left:    (deref output)[component] += (deref left)[component]
        case .Above:   (deref output)[component] += (deref above)[component]
        case .Average: (deref output)[component] += ((deref left)[component] + (deref above)[component] + round) >> 1
        case .None:    return
        }
    }
}
