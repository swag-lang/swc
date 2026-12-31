#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Picture

using Core, Pixel

private func blendText(blend: ImageLayerBlend)->string
{
    let shown = texts()
    switch blend
    {
    case .Normal:       return ""
    case .PassThrough:  return shown.ui_BlendPassThrough
    case .Dissolve:     return shown.ui_BlendDissolve
    case .Darken:       return shown.ui_BlendDarken
    case .Multiply:     return shown.ui_BlendMultiply
    case .ColorBurn:    return shown.ui_BlendColorBurn
    case .LinearBurn:   return shown.ui_BlendLinearBurn
    case .DarkerColor:  return shown.ui_BlendDarkerColor
    case .Lighten:      return shown.ui_BlendLighten
    case .Screen:       return shown.ui_BlendScreen
    case .ColorDodge:   return shown.ui_BlendColorDodge
    case .LinearDodge:  return shown.ui_BlendLinearDodge
    case .LighterColor: return shown.ui_BlendLighterColor
    case .Overlay:      return shown.ui_BlendOverlay
    case .SoftLight:    return shown.ui_BlendSoftLight
    case .HardLight:    return shown.ui_BlendHardLight
    case .VividLight:   return shown.ui_BlendVividLight
    case .LinearLight:  return shown.ui_BlendLinearLight
    case .PinLight:     return shown.ui_BlendPinLight
    case .HardMix:      return shown.ui_BlendHardMix
    case .Difference:   return shown.ui_BlendDifference
    case .Exclusion:    return shown.ui_BlendExclusion
    case .Subtract:     return shown.ui_BlendSubtract
    case .Divide:       return shown.ui_BlendDivide
    case .Hue:          return shown.ui_BlendHue
    case .Saturation:   return shown.ui_BlendSaturation
    case .Color:        return shown.ui_BlendColor
    case .Luminosity:   return shown.ui_BlendLuminosity
    case .Unknown:      return shown.ui_BlendUnknown
    }
}

private func addPart(result: *String, part: string)
{
    if part.count
    {
        result.append(" · ")
        result.append(part)
    }
}

// Describes how a document shows a layer or a mask. It is empty for a plain opaque layer.
// The picture in view keeps the stored samples, so what decoding leaves out is named too.
func layerStateText(info: *const ImageFrameInfo)->String
{
    var result: #returntype
    if info.kind != .Layer and info.kind != .Mask
    {
        return result
    }

    let shown = texts()
    let state = ref info.layerState
    if info.x or info.y
    {
        addPart(ref result, Format.toString(shown.ui_ItemOrigin, info.x, info.y).toString())
    }

    if info.kind == .Mask
    {
        addPart(ref result, state.isMaskDisabled ? shown.ui_ItemDisabled : "")
        addPart(ref result, state.isMaskInverted ? shown.ui_ItemInverted : "")
        addPart(ref result, state.isMaskAdjusted ? shown.ui_ItemAdjusted : "")
        return result
    }

    addPart(ref result, state.isHidden ? shown.ui_ItemHidden : "")
    addPart(ref result, state.isClipped ? shown.ui_ItemClipped : "")
    addPart(ref result, blendText(state.blend))
    let opacity = cast(s32, Math.round(state.opacity * state.fillOpacity * 100))
    if opacity != 100
    {
        var share = Format.toString("%", opacity)
        share += "%"
        addPart(ref result, Format.toString(shown.ui_ProbeAlpha, share).toString())
    }

    addPart(ref result, state.hasEffects ? shown.ui_ItemEffects : "")
    return result
}
