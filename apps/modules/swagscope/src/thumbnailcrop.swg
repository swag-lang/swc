#global #[Swag.StrictSafety]
using Core, Pixel

private const CropSampleSide = 48

// A projection along one trim axis. Keep the contours inside the frame and avoid crossing them
// at either of the two new edges. The starting and ending edges of the original are free.
struct ThumbnailCropAxis
{
    edges: [CropSampleSide] f32
}

impl ThumbnailCropAxis
{
    mtd const offset(coverage: f32)->f32
    {
        if coverage >= 1
        {
            return 0.5
        }

        var sum: [CropSampleSide + 1] f32
        var baseline = Swag.F32.Max
        for edge, line in .edges
        {
            sum[line + 1] = sum[line] + edge
            baseline      = Math.min(baseline, edge)
        }

        let span        = CropSampleSide * coverage
        let travel      = CropSampleSide - span
        var best        = -Swag.F32.Max
        var chosen: s32 = CropSampleSide / 2
        for step in 0 to CropSampleSide
        {
            let start  = step * travel / CropSampleSide
            let finish = Math.min(cast(f32, CropSampleSide), start + span)
            let inside = interpolate(sum[0 to], finish) - interpolate(sum[0 to], start)
            let before = step == 0 ? 0 : interpolate(.edges[0 to], start - 0.5) - baseline
            let after  = step == CropSampleSide ? 0 : interpolate(.edges[0 to], finish - 0.5) - baseline
            let score  = inside - 3 * (before + after)

            let closer = Math.abs(step - CropSampleSide / 2) < Math.abs(chosen - CropSampleSide / 2)
            if score > best + 0.001 or (Math.abs(score - best) <= 0.001 and closer)
            {
                best   = score
                chosen = step
            }
        }

        return cast(f32, chosen) / CropSampleSide
    }

    private func interpolate(values: [..] const f32, position: f32)->f32
    {
        let last    = cast(s32, values.count) - 1
        let clamped = Math.clamp(position, 0, last)
        let line    = cast(s32, clamped)
        return Math.lerp(values[line], values[Math.min(line + 1, last)], clamped - line)
    }
}

struct ThumbnailCropSample
{
    pixels: [CropSampleSide, CropSampleSide] Math.Vector3
}

impl ThumbnailCropSample
{
    mtd const measure(across: bool)->ThumbnailCropAxis
    {
        const Radius = 5
        var result: #returntype
        for line in CropSampleSide
        {
            for at in 1 until CropSampleSide - 1
            {
                // Accumulate the signed gradient before measuring its magnitude. A continuous
                // contour survives the average, whereas fine texture largely cancels.
                var gradient: Math.Vector3
                for delta in -Radius to Radius
                {
                    let neighbor = Math.clamp(line + delta, 0, CropSampleSide - 1)
                    if across
                    {
                        gradient += .pixels[at + 1, neighbor] - .pixels[at - 1, neighbor]
                    }
                    else
                    {
                        gradient += .pixels[neighbor, at + 1] - .pixels[neighbor, at - 1]
                    }
                }

                let position = (2 * cast(f32, at) - CropSampleSide + 1) / (CropSampleSide - 1)
                let weight   = 1 - Math.abs(position)
                let strength = Math.abs(gradient.x) + Math.abs(gradient.y) + Math.abs(gradient.z)
                result.edges[line] += strength * weight * weight
            }
        }

        return result
    }
}

func thumbnailCropSample(image: *const Image)->ThumbnailCropSample
{
    let sample = image.resized(CropSampleSide, CropSampleSide, .Bilinear)
    var result: #returntype
    for y in CropSampleSide
    {
        for x in CropSampleSide
        {
            let color = sample.pixelColor(x, y)
            let alpha = cast(f32, color.a) / (255 * 255)
            result.pixels[y, x] = {color.r * alpha, color.g * alpha, color.b * alpha}
        }
    }

    return result
}
