#global internal

using Core, Core.Math, Core.Errors

public impl Environment
{
    // Creates a linear HDR panorama of the daylight dome around an authored sun.
    //
    // `towardSun` is a world-space direction in Prism's Y-up frame. It must have a
    // finite, nonzero length and point above the horizon. The panorama has no solar
    // disk and adds no direct light. Place a directional light to supply that light.
    func daylightImage(towardSun: Vector3, atmosphere = SolarAtmosphere.Terrestrial)->Pixel.Image fail
    {
        let length = towardSun.length()
        if not Math.isFinite(length) or length <= 0 or towardSun.y <= 0
        {
            fail BadParameterError{"Daylight needs a finite sun direction above the horizon."}
        }

        let sky = SolarSky.createToward(towardSun / length, atmosphere, {1, 1, 1})
        return sky.image()
    }
}

// A Preetham clear sky at 20 degrees north. The direct source lights the scene; the panorama
// carries only atmospheric dome illumination, without a visible solar disk.
struct SolarSky
{
    sun:        RenderLight
    zenith:     Vector3     // CIE x, y and luminance, divided by the Perez distribution at the zenith.
    atmosphere: SolarAtmosphere
    sunTint:    Vector3
}

impl SolarSky
{
    const Radius   = 0.00465_f32     // Angular radius of the sun in radians.
    const Latitude = 20_f32
    const Width    = 128
    const Height   = Width / 2

    func turbidity(atmosphere: SolarAtmosphere)->f32
    {
        switch atmosphere
        {
        case .Clear:       return 1.8
        case .Terrestrial: return 2.5
        case .Hazy:        return 5.5
        }
    }

    // Perez coefficients for the CIE x chromaticity at turbidity `t`.
    func xCoefficients(t: f32)->[5] f32
    {
        return [-0.0193 * t - 0.2592,
                -0.0665 * t + 0.0008,
                -0.0004 * t + 0.2125,
                -0.0641 * t - 0.8989,
                -0.0033 * t + 0.0452]
    }

    // Perez coefficients for the CIE y chromaticity at turbidity `t`.
    func yCoefficients(t: f32)->[5] f32
    {
        return [-0.0167 * t - 0.2608,
                -0.0950 * t + 0.0092,
                -0.0079 * t + 0.2102,
                -0.0441 * t - 1.6537,
                -0.0109 * t + 0.0529]
    }

    // Perez coefficients for luminance at turbidity `t`.
    func luminanceCoefficients(t: f32)->[5] f32
    {
        return [0.1787 * t - 1.4630,
                -0.3554 * t + 0.4275,
                -0.0227 * t + 5.3251,
                0.1206 * t - 2.5771,
                -0.0670 * t + 0.3703]
    }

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

    func create(hour: f32, atmosphere: SolarAtmosphere, sunColor: Vector3)->SolarSky
    {
        let hourAngle = Math.toRadians((hour - 12) * 15)
        let latitude  = Math.toRadians(Latitude)
        let height    = Math.max(Math.cos(hourAngle), 0)
        let toSun     = Vector3{-Math.sin(hourAngle), height * Math.cos(latitude), height * Math.sin(latitude)}.normalized()
        return createToward(toSun, atmosphere, sunColor)
    }

    func createToward(toSun: Vector3, atmosphere: SolarAtmosphere, sunColor: Vector3)->SolarSky
    {
        let theta   = Math.acos(Math.clamp(toSun.y, 0, 1))
        let theta2  = theta * theta
        let theta3  = theta2 * theta
        let t       = turbidity(atmosphere)
        let xCoeffs = xCoefficients(t)
        let yCoeffs = yCoefficients(t)
        let lCoeffs = luminanceCoefficients(t)
        let x       = (0.00165 * theta3 - 0.00374 * theta2 + 0.00208 * theta) * t * t +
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
        let tint     = Vector3{Math.max(sunColor.x, 0), Math.max(sunColor.y, 0), Math.max(sunColor.z, 0)}
        // Preetham's aerosol optical depth varies with turbidity and wavelength
        // to the power -1.3. Apply the difference from the terrestrial fit at
        // representative red, green and blue wavelengths of 610, 550 and 460 nm.
        let aerosol    = (t - turbidity(.Terrestrial)) * 0.046083658_f32
        let extinction = Vector3{0.15, 0.23, 0.38} + Vector3{1.90139, 2.17535, 2.74419} * aerosol
        let color      = Vector3{Math.exp(-extinction.x * mass), Math.exp(-extinction.y * mass),
                                 Math.exp(-extinction.z * mass)} * daylight * tint

        var result: SolarSky
        result.atmosphere    = atmosphere
        result.sunTint       = tint
        result.sun           = RenderLight.from({kind: .Directional, color: color, intensity: 1, angularDiameter: 2 * Radius})
        result.sun.direction = -toSun
        result.zenith        = {x / zenithDistribution(xCoeffs, theta, toSun.y),
                                y / zenithDistribution(yCoeffs, theta, toSun.y),
                                0.06_f32 * luminance / zenithDistribution(lCoeffs, theta, toSun.y)}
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
        let t              = turbidity(.atmosphere)
        let xCoeffs        = xCoefficients(t)
        let yCoeffs        = yCoefficients(t)
        let lCoeffs        = luminanceCoefficients(t)
        let xScale         = .zenith.x * horizon(xCoeffs, up)
        let yScale         = .zenith.y * horizon(yCoeffs, up)
        let luminanceScale = .zenith.z * horizon(lCoeffs, up)
        let vertical       = up * sunUp
        for projected, column in azimuth
        {
            let cosine        = Math.clamp(projected * horizontal + vertical, -1, 1)
            let angle         = Math.acos(cosine)
            let cosineSquared = cosine * cosine
            let x             = xScale * scattering(xCoeffs, angle, cosineSquared)
            let y             = Math.max(yScale * scattering(yCoeffs, angle, cosineSquared), 0.001)
            let cieY          = luminanceScale * scattering(lCoeffs, angle, cosineSquared)
            let ratio         = cieY / y
            let cieX          = ratio * x
            let cieZ          = ratio * (1 - x - y)
            pixels[column] = Vector3{Math.max(3.2406 * cieX - 1.5372 * cieY - 0.4986 * cieZ, 0),
                                     Math.max(-0.9689 * cieX + 1.8758 * cieY + 0.0415 * cieZ, 0),
                                     Math.max(0.0557 * cieX - 0.2040 * cieY + 1.0570 * cieZ, 0)} * .sunTint
        }
    }
}

// A procedural sun replaces the first live directional light when available.
// A panorama contributes its own light after all authored slots, in raster and traced lighting.
func solarLightSlot(lights: [..] const RenderLight, sun: RenderLight)->u64
{
    if sun.live
    {
        if sun.fromPanorama
        {
            return lights.count
        }

        for light, slot in lights where light.live and light.kind == .Directional
        {
            return slot
        }

        return lights.count
    }

    return Swag.U64.Max
}
