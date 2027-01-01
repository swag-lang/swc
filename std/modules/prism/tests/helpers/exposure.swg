#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// The push constants with which the shader of the histogram counts a source of `width` by `height` texels.
func countingPush(width, height: u32)->Shading.HistogramPush
{
    return {tables: [0, 0, 0, PostProcess.histogramFractionScale(width, height)],
            size: [cast(s32, width), cast(s32, height), cast(s32, PostProcess.HistogramStripes), 0],
            range: [PostProcess.MinLog2, PostProcess.RangeLog2, PostProcess.HistogramWeightBase, PostProcess.HistogramWeightAccent]}
}

// The push constants with which the shader of the exposure meters a histogram, without adaptation.
func meteringPush(settings: AutoExposure, scale: f32)->Shading.ExposurePush
{
    return {tables: [0, 0, 1, PostProcess.HistogramStripes],
            range: [PostProcess.MinLog2, PostProcess.RangeLog2, scale, settings.compensation],
            limits: [settings.minEv100, settings.maxEv100, 1, settings.lowPercentile],
            extra: [settings.highPercentile, 0], gray: -Math.log2(1.2 * settings.middleGray)}
}
