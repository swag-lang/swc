#global internal

using Core, Core.Math

// Pixel storage starts at the nadir. Match the azimuth of projectPanorama.
// Integrate each row between its latitude boundaries, including the polar caps.
private struct PanoramaRow
{
    up, radius, area: f32
}

private impl PanoramaRow
{
    func of(y, width, height: s32)->PanoramaRow
    {
        let step  = Math.ConstF32.Pi / cast(f32, height)
        let angle = (cast(f32, y) + 0.5) * step
        let r     = Math.sin(angle)
        return {-Math.cos(angle), r, 4 * Math.ConstF32.Pi * r * Math.sin(step * 0.5) / cast(f32, width)}
    }

    mtd const direction(x, width: s32)->Vector3
    {
        let phi = ((cast(f32, x) + 0.5) / cast(f32, width) - 0.5) * (2 * Math.ConstF32.Pi)
        return {Math.cos(phi) * .radius, .up, Math.sin(phi) * .radius}
    }
}

private func skyLuminance(color: Vector3)->f32 => color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722

// Split a concentrated lobe from a private, linear RGB copy. Never add a
// directional light on top of the original radiance. A direction on the unit
// sphere, unlike a centroid in texture space, crosses the panorama seam.
func splitPanoramaSun(image: *Pixel.Image)->RenderLight
{
    Swag.assert(image.pixelFormat == .RGBF32)
    let pixels = cast([*] Vector3, image.pixels.storage())
    var energy = 0.0_f64
    for y in image.height
    {
        let row = PanoramaRow.of(y, image.width, image.height)
        var sum = 0.0_f64
        for x in image.width
        {
            let color = pixels[y * image.width + x]
            if not color.isFinite() or color.x < 0 or color.y < 0 or color.z < 0
            {
                return {}
            }

            sum += cast(f64, skyLuminance(color))
        }

        energy += sum * cast(f64, row.area)
    }

    // Work in stops relative to the spherical mean so exposure does not
    // change the classification. Keep three stops of highlights in the sky.
    let cutoff = cast(f32, energy) * (8 / (4 * Math.ConstF32.Pi))
    if cutoff <= 0 or not Math.isFinite(cutoff)
    {
        return {}
    }

    var moment: Vector3
    var flux = 0.0_f32
    for y in image.height
    {
        let row = PanoramaRow.of(y, image.width, image.height)
        for x in image.width
        {
            let excess = skyLuminance(pixels[y * image.width + x]) - cutoff
            if excess > 0
            {
                let weight = excess * row.area
                moment += row.direction(x, image.width) * weight
                flux += weight
            }
        }
    }

    // Require at least one percent of total energy and reject competing or broad sources.
    let length = moment.length()
    if flux < 0.01 * cast(f32, energy) or length < 0.94 * flux or moment.y <= 0 or not Math.isFinite(length)
    {
        return {}
    }

    let axis = moment / length
    var direct, direction: Vector3
    var spread = 0.0_f32
    for y in image.height
    {
        let row = PanoramaRow.of(y, image.width, image.height)
        for x in image.width
        {
            let index = y * image.width + x
            let color = pixels[index]
            let value = skyLuminance(color)
            if value <= cutoff
            {
                continue
            }

            // Taper between ten and twenty degrees from the dominant direction.
            let toward = row.direction(x, image.width)
            let cosine = axis.dot(toward)
            let share  = Math.smoothstep(0.9396926_f32, 0.9848078, cosine)
            let excess = color * ((1 - cutoff / value) * share)
            let weight = skyLuminance(excess) * row.area
            direct        += excess * row.area
            direction     += toward * weight
            spread        += (1 - cosine) * weight
            pixels[index] -= excess
        }
    }

    let power = skyLuminance(direct)
    if power <= 0
    {
        return {}
    }

    // Match the angular second moment of a uniformly bright disk.
    let diameter = 4 * Math.sqrt(Math.max(spread / power, 0))
    var result = RenderLight.from({kind: .Directional, color: direct, intensity: 1, angularDiameter: Angle.fromRadians(diameter)})
    result.direction    = -direction.normalized()
    result.fromPanorama = true
    return result
}
