#global #[Swag.StrictSafety, Swag.NeverLocks]

// @LICENCE: MIT
// @ORIGIN: FastNoise Legacy, https://github.com/Auburn/FastNoiseLite/tree/FastNoise-Legacy
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#fastnoise

#global namespace Noise
#global #[Swag.Safety(.Overflow | .Math | .NaN, false)]

// The kinds of noise a [[Core.Noise.FastNoise]] can sample.
public enum FastNoiseKind
{
    Perlin                      // Basic Perlin noise.
    PerlinFractalFbm            // Fractal Brownian motion using Perlin noise.
    PerlinFractalBillow         // Billow-style fractal using Perlin noise.
    PerlinFractalRigidMulti     // Rigid multifractal using Perlin noise.
    Value                       // Basic value noise.
    ValueFractalFbm             // Fractal Brownian motion using value noise.
    ValueFractalBillow          // Billow-style fractal using value noise.
    ValueFractalRigidMulti      // Rigid multifractal using value noise.
}

// A 2D noise generator that combines a noise kind with fractal layering settings.
//
// [[Core.Noise.FastNoise.sample]] scales the coordinates by `frequency` and returns the configured
// kind; the fractal methods sample the coordinates as given.
public struct FastNoise
{
    public
    {
        kind:       FastNoiseKind = .Perlin     // Type of noise to generate.
        seed:       s32 = 1337     // Seed value for noise generation.
        octaves:    u32 = 3        // The number of sampled layers; must be at least one.
        frequency:  f32 = 0.01     // Coordinate scale applied before sampling.
        lacunarity: f32 = 2.0      // Frequency multiplier between successive layers.
        gain:       f32 = 0.5      // Amplitude multiplier between successive layers.
    }
}

impl FastNoise
{
    private mtd const validateFractalParameters()
    {
        // Device callers validate the generator before dispatch.
        #static if #arch != Swag.TargetArch.SpirV
        {
            Swag.assert(.octaves > 0)
            Swag.assert(.lacunarity > 0)
            Swag.assert(.gain >= 0)
        }
    }

    mtd const fractalBounding()->f32
    {
        if .octaves <= 1
        {
            return 1
        }

        var amp        = .gain
        var ampFractal = 1.0

        for _ in .octaves - 1
        {
            ampFractal += amp
            amp        *= .gain
        }

        return 1.0 / ampFractal
    }

    // Sums `octaves` layers of the noise `Kind` names, each one finer and fainter than the last.
    #[Swag.Inline]
    private mtd const fractal!{Kind: FastNoiseKind}(x, y: f32)->f32
    {
        .validateFractalParameters()
        var xi  = x
        var yi  = y
        var sum = layer!{Kind}(xi, yi, .seed)
        var amp = 1.0

        for _ in .octaves - 1
        {
            xi, yi *= .lacunarity
            amp    *= .gain
            sum    += layer!{Kind}(xi, yi, .seed) * amp
        }

        return sum * .fractalBounding()
    }

    // Returns one layer of the fractal noise `Kind` names.
    #[Swag.Inline]
    private func layer!{Kind: FastNoiseKind}(x, y: f32, seed: s32)->f32
    {
        #static if Kind == FastNoiseKind.PerlinFractalFbm
        {
            return Noise.perlin(x, y, seed)
        }
        else if Kind == FastNoiseKind.PerlinFractalBillow
        {
            return Math.abs(Noise.perlin(x, y, seed)) * 2 - 1
        }
        else if Kind == FastNoiseKind.PerlinFractalRigidMulti
        {
            return 1 - Math.abs(Noise.perlin(x, y, seed))
        }
        else if Kind == FastNoiseKind.ValueFractalFbm
        {
            return Noise.value(x, y, seed)
        }
        else if Kind == FastNoiseKind.ValueFractalBillow
        {
            return Math.abs(Noise.value(x, y, seed)) * 2 - 1
        }
        else
        {
            return 1 - Math.abs(Noise.value(x, y, seed))
        }
    }

    // Returns fractal Brownian motion built from Perlin noise at (`x`, `y`).
    public mtd const perlinFractalFbm(x, y: f32)->f32 => .fractal!{FastNoiseKind.PerlinFractalFbm}(x, y)

    // Returns a billow fractal built from Perlin noise at (`x`, `y`).
    public mtd const perlinFractalBillow(x, y: f32)->f32 => .fractal!{FastNoiseKind.PerlinFractalBillow}(x, y)

    // Returns a rigid multifractal built from Perlin noise at (`x`, `y`).
    public mtd const perlinFractalRigidMulti(x, y: f32)->f32 => .fractal!{FastNoiseKind.PerlinFractalRigidMulti}(x, y)

    // Returns fractal Brownian motion built from value noise at (`x`, `y`).
    public mtd const valueFractalFbm(x, y: f32)->f32 => .fractal!{FastNoiseKind.ValueFractalFbm}(x, y)

    // Returns a billow fractal built from value noise at (`x`, `y`).
    public mtd const valueFractalBillow(x, y: f32)->f32 => .fractal!{FastNoiseKind.ValueFractalBillow}(x, y)

    // Returns a rigid multifractal built from value noise at (`x`, `y`).
    public mtd const valueFractalRigidMulti(x, y: f32)->f32 => .fractal!{FastNoiseKind.ValueFractalRigidMulti}(x, y)

    // Returns the configured kind of noise at (`x`, `y`) scaled by `frequency`, in the range -1 to 1.
    public mtd const sample(x, y: f32)->f32
    {
        .validateFractalParameters()
        #static if #arch != Swag.TargetArch.SpirV
        {
            Swag.assert(.frequency >= 0)
        }

        var result: f32

        let xi = x * .frequency
        let yi = y * .frequency

        switch #complete .kind
        {
        case .Perlin:                  result = Noise.perlin(xi, yi, .seed)
        case .PerlinFractalFbm:        result = .perlinFractalFbm(xi, yi)
        case .PerlinFractalBillow:     result = .perlinFractalBillow(xi, yi)
        case .PerlinFractalRigidMulti: result = .perlinFractalRigidMulti(xi, yi)
        case .Value:                   result = Noise.value(xi, yi, .seed)
        case .ValueFractalFbm:         result = .valueFractalFbm(xi, yi)
        case .ValueFractalBillow:      result = .valueFractalBillow(xi, yi)
        case .ValueFractalRigidMulti:  result = .valueFractalRigidMulti(xi, yi)
        }

        return Math.clamp(result, -1.0, 1.0)
    }
}
