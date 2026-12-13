#global internal

using Core, Core.Math

// A Preetham clear sky at 20 degrees north with turbidity 2.5. Radiance uses the renderer's
// relative light units. The solar disk stays out of the panorama because it has its own light.
struct SolarSky
{
    sun:    RenderLight
    disk:   Vector4     // Radiance of the visible solar disk.
    zenith: Vector3     // CIE x, y and luminance, divided by the Perez distribution at the zenith.
}

impl SolarSky
{
    const Turbidity = 2.5_f32
    const Radius    = 0.00465_f32     // Angular radius of the sun in radians.
    const Latitude  = 20_f32
    const Width     = 128
    const Height    = Width / 2

    // Perez coefficients for x, y and luminance, evaluated at Turbidity.
    const X:         [5] f32 = [-0.30745, -0.16545, 0.21150, -1.05915, 0.03695]
    const Y:         [5] f32 = [-0.30255, -0.22830, 0.19045, -1.76395, 0.02565]
    const Luminance: [5] f32 = [-1.01625, -0.46100, 5.26835, -2.27560, 0.20280]

    func horizon(coefficients: [..] const f32, up: f32)->f32
    {
        return 1 + coefficients[0] * Math.exp(coefficients[1] / Math.max(up, 0.01))
    }

    func scattering(coefficients: [..] const f32, angle, cosineSquared: f32)->f32
    {
        return 1 + coefficients[2] * Math.exp(coefficients[3] * angle) + coefficients[4] * cosineSquared
    }

    func zenithDistribution(coefficients: [..] const f32, angle, cosine: f32)->f32
    {
        return horizon(coefficients, 1) * scattering(coefficients, angle, cosine * cosine)
    }

    func create(hour: f32)->SolarSky
    {
        let hourAngle = Math.toRadians((hour - 12) * 15)
        let latitude  = Math.toRadians(Latitude)
        let height    = Math.max(Math.cos(hourAngle), 0)
        let toSun     = Vector3{-Math.sin(hourAngle), height * Math.cos(latitude), height * Math.sin(latitude)}.normalized()
        let theta     = Math.acos(Math.clamp(toSun.y, 0, 1))
        let theta2    = theta * theta
        let theta3    = theta2 * theta
        let t         = Turbidity
        let x         = (0.00165 * theta3 - 0.00374 * theta2 + 0.00208 * theta) * t * t +
                        (-0.02902 * theta3 + 0.06377 * theta2 - 0.03202 * theta + 0.00394) * t +
                        0.11693 * theta3 - 0.21196 * theta2 + 0.06052 * theta + 0.25885
        let y = (0.00275 * theta3 - 0.00610 * theta2 + 0.00316 * theta) * t * t +
                (-0.04214 * theta3 + 0.08970 * theta2 - 0.04153 * theta + 0.00515) * t +
                0.15346 * theta3 - 0.26756 * theta2 + 0.06670 * theta + 0.26688
        let chi       = (4.0 / 9.0 - t / 120.0) * (Math.ConstF32.Pi - 2 * theta)
        let luminance = cast(f32, Math.max((4.0453 * t - 4.9710) * Math.tan(chi) - 0.2155 * t + 2.4192, 0))

        // Kasten–Young optical air mass, with a Beer–Lambert fit for Rayleigh and aerosol
        // extinction in the three display channels. Ground occludes the light at sunset.
        let degrees  = theta * 180 / Math.ConstF32.Pi
        let mass     = 1 / (toSun.y + 0.50572 * Math.pow(96.07995 - degrees, -1.6364))
        let daylight = 8 * Math.smoothstep(0, Math.sin(Radius), toSun.y)
        let color    = Vector3{Math.exp(-0.15 * mass), Math.exp(-0.23 * mass), Math.exp(-0.38 * mass)} * daylight

        var result: SolarSky
        result.sun = RenderLight.from({kind: .Directional, color: color, intensity: 1, angularDiameter: 2 * Radius})
        result.sun.direction = -toSun
        let disk = color / (Math.ConstF32.Pi * result.sun.extentX * result.sun.extentX)
        result.disk   = {disk.x, disk.y, disk.z, 0}
        result.zenith = {x / zenithDistribution(X, theta, toSun.y),
                         y / zenithDistribution(Y, theta, toSun.y),
                         0.06_f32 * luminance / zenithDistribution(Luminance, theta, toSun.y)}
        return result
    }

    mtd const image()->Pixel.Image
    {
        var result = Pixel.Image.create(Width, Height, .RGBF32)
        let texels = Swag.makeSlice(cast([*] Vector3, result.pixels.storage()), Width * Height)
        let toSun  = -.sun.direction
        var azimuth: [Width] f32
        for column in Width
        {
            let phi = ((cast(f32, column) + 0.5) / Width - 0.5) * Math.ConstF32.TwoPi
            azimuth[column] = Math.cos(phi) * toSun.x + Math.sin(phi) * toSun.z
        }

        // Pixel.Image stores the bottom row first.
        for row in Height / 2
        {
            let theta = (cast(f32, row) + 0.5) * (Math.ConstF32.Pi / Height)
            let start = (Height - 1 - row) * Width
            .radianceRow(texels[start until start + Width], azimuth, Math.cos(theta), Math.sin(theta), toSun.y)
        }

        // Below the horizon the model uses that same horizon radiance, dimmed toward the ground.
        var horizonColors: [Width] Vector3
        .radianceRow(horizonColors, azimuth, 0, 1, toSun.y)
        for row in Height / 2
        {
            let theta  = (cast(f32, Height - 1 - row) + 0.5) * (Math.ConstF32.Pi / Height)
            let ground = 0.15_f32 + 0.85 * Math.smoothstep(-0.12, 0, Math.cos(theta))
            let start  = cast(u64, row * Width)
            for color, column in horizonColors
            {
                texels[start + column] = color * ground
            }
        }

        return result
    }

    mtd const radianceRow(pixels: [..] Vector3, azimuth: [..] const f32, up, horizontal, sunUp: f32)
    {
        let xScale         = .zenith.x * horizon(X, up)
        let yScale         = .zenith.y * horizon(Y, up)
        let luminanceScale = .zenith.z * horizon(Luminance, up)
        let vertical       = up * sunUp
        for projected, column in azimuth
        {
            let cosine        = Math.clamp(projected * horizontal + vertical, -1, 1)
            let angle         = Math.acos(cosine)
            let cosineSquared = cosine * cosine
            let x             = xScale * scattering(X, angle, cosineSquared)
            let y             = Math.max(yScale * scattering(Y, angle, cosineSquared), 0.001)
            let cieY          = luminanceScale * scattering(Luminance, angle, cosineSquared)
            let ratio         = cieY / y
            let cieX          = ratio * x
            let cieZ          = ratio * (1 - x - y)
            pixels[column] = {Math.max(3.2406 * cieX - 1.5372 * cieY - 0.4986 * cieZ, 0),
                              Math.max(-0.9689 * cieX + 1.8758 * cieY + 0.0415 * cieZ, 0),
                              Math.max(0.0557 * cieX - 0.2040 * cieY + 1.0570 * cieZ, 0)}
        }
    }
}

// Replaces the first live directional light in slot order, or appends the sun after all slots.
// Both raster and traced lighting use this rule and preserve every other authored light.
func solarLightSlot(lights: [..] const RenderLight, sun: RenderLight)->u64
{
    if sun.live
    {
        for light, slot in lights where light.live and light.kind == .Directional
        {
            return slot
        }

        return lights.count
    }

    return Swag.U64.Max
}
