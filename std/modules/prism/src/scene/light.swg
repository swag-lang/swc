#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A light index that names no light.
const NoLight = Swag.U32.Max

// The shape of the light a [[Prism.Light]] emits.
//
// The first three are the punctual lights of glTF `KHR_lights_punctual`. A point or spot light
// with a [[Prism.Light.radius]] is a sphere of light, and a directional light with an
// [[Prism.Light.angularDiameter]] a disk in the sky; the others are area lights of Prism, which
// glTF has no extension for yet.
enum LightKind
{
    Directional     // Parallel rays along the node's -Z axis, as from the sun.
    Point           // Light in every direction from the node's origin, or from a sphere around it.
    Spot            // A cone of light from the node's origin around its -Z axis.
    Tube            // A capsule along the node's X axis, centered on its origin.
    Rect            // A rectangle in the node's XY plane, centered on its origin, facing -Z.
    Disk            // A disk in the node's XY plane, centered on its origin, facing -Z.
}

// A light of a [[Prism.Scene]]: the punctual lights of the glTF `KHR_lights_punctual` extension,
// and the sized and area lights of Prism.
//
// A node places the light: it shines from the node's origin and along its -Z axis, and its X and
// Y axes orient the tube, rectangle and disk shapes. As `KHR_lights_punctual` says, the node's
// scale moves the light but changes neither its size, its range nor its intensity.
//
// Units are photometric, and `intensity` reads in the unit of its kind:
//
// | Kind | `intensity` | Shape |
// | --- | --- | --- |
// | `Directional` | lux (lm/m²), the illuminance at normal incidence | `angularDiameter` |
// | `Point`, `Spot` | candela (lm/sr), the luminous intensity | `radius` |
// | `Tube` | candela, the mean luminous intensity over all directions, as a point light of the same flux | `radius`, `length` |
// | `Rect`, `Disk` | nit (cd/m²), the luminance of the emitting face | `width` and `height`, or `radius` |
//
// A sized point, spot or tube light spreads the same intensity over its surface, so it lights a
// far surface like its punctual counterpart; seen broadside, a thin tube shows `4 / pi` times
// its intensity, and end on, almost none. An area light emits the same luminance from every
// point of its face, toward -Z only unless `twoSided`; its brightness grows with its area.
// [[Prism.Light.power]] and [[Prism.Light.setPower]] convert from and to the luminous flux in
// lumens of a lamp's specification.
struct Light
{
    public
    {
        name:            String                    // Name given by the source file, possibly empty.
        kind:            LightKind = .Point        // Shape of the emitted light.
        color:           Vector3   = {1, 1, 1}     // Linear color.
        intensity:       f32       = 1             // Brightness in lux, candela or nits, by `kind`.
        range:           f32                       // Distance where a point, spot or area light ends, 0 for no end.
        squaredRange:    bool                      // Whether the fade toward `range` is squared, as Unreal does. It is that of glTF otherwise.
        innerConeAngle:  Angle                     // Angle from the spot axis where the falloff starts.
        outerConeAngle:  Angle     = Angle.fromRadians(Math.ConstF32.Pi / 4)     // Angle from the spot axis where the light ends.
        radius:          f32                       // Radius in meters of a point or spot sphere, of a tube, or of a disk; 0 for a punctual light.
        length:          f32                       // Length in meters of a tube, between the centers of its end caps.
        width:           f32       = 1             // Width in meters of a rectangle, along the node's X axis.
        height:          f32       = 1             // Height in meters of a rectangle, along the node's Y axis.
        barnDoorAngle:   Angle                     // Angle from the axis of a rectangle to the four flaps around it.
        barnDoorLength:  f32                       // Length in meters of these flaps, which hide the rectangle from the sides; 0 for none.
        twoSided:        bool                      // Whether a rectangle or disk emits from both faces.
        atmosphereSlot:  u8                        // A directional source of the visible atmosphere, numbered 1 or 2. Zero leaves the sky unchanged.
        angularDiameter: Angle                     // Apparent diameter of a directional light's disk: 0.53 degrees for the sun.
        scatteringScale: f32       = 1             // Multiplier for light scattered by volumetric fog.
        indirectScale:   f32       = 1             // Multiplier for diffuse light bounced by the probes and final gather.
        bakedShadowKey:  u32                       // Unique baked light key from 1 to 0xFFFFFF, or zero. Matches [[Prism.BakedShadowMap.lightKeys]].
    }
}

impl Light
{
    // Returns the area in square meters of the emitting face of a rect or disk light, and of the
    // surface of a sized point, spot or tube light; zero for a punctual or directional light.
    mtd const area()->f32
    {
        let r = Math.max(.radius, 0)
        switch .kind
        {
        case .Rect:         return Math.max(.width, 0) * Math.max(.height, 0)
        case .Disk:         return Math.ConstF32.Pi * r * r
        case .Tube:         return 2 * Math.ConstF32.Pi * r * Math.max(.length, 0) + 4 * Math.ConstF32.Pi * r * r
        case .Point, .Spot: return 4 * Math.ConstF32.Pi * r * r
        default:            return 0
        }
    }

    // Returns the light's nominal luminous flux in lumens, from its intensity.
    //
    // For spots the conversion assumes uniform intensity through the outer cone. The rendered
    // cone tapers between the inner and outer angles, reducing the integrated flux.
    //
    // A point or tube light of `I` candela emits `4 pi I` lumens; a spot light, `2 pi (1 - cos
    // outer) I` lumens into its cone; a rect or disk light of `L` nits, `pi L A` lumens from each
    // emitting face of area `A`. A directional light has no finite flux: ask for its illuminance.
    mtd const power()->f32
    {
        Swag.assert(.kind != .Directional, "a directional light has no luminous flux")
        return .intensity * .powerPerIntensity()
    }

    // Sets the intensity that makes the light emit `lumens` of luminous flux, as [[Prism.Light.power]]
    // converts it. The shape must be set first: an area light without area keeps an intensity of zero.
    mtd setPower(lumens: f32)
    {
        Swag.assert(.kind != .Directional, "a directional light has no luminous flux")
        let perIntensity = .powerPerIntensity()
        .intensity = perIntensity > 0 ? Math.max(lumens, 0) / perIntensity : 0
    }

    // Returns the luminance in nits of the light's emitting surface: its intensity for a rect or
    // disk light; for a sized point, spot or tube light, that of a Lambertian surface emitting
    // its flux, `4 I / A` (`I / (pi r^2)` for a sphere); and the illuminance over the solid angle
    // of the disk for a directional light. Zero for a punctual light, whose luminance is unbounded.
    mtd const luminance()->f32
    {
        let r = Math.max(.radius, 0)
        switch .kind
        {
        case .Rect, .Disk:
            return .intensity

        case .Point, .Spot:
            return r > 0 ? .intensity / (Math.ConstF32.Pi * r * r) : 0

        case .Tube:

            // A Lambertian capsule that emits the flux of a point light of the same intensity.
            let surface = .area()
            return surface > 0 ? 4 * .intensity / surface : 0

        case .Directional:
            let sinRadius = Math.sin(.angularDiameter.radians * 0.5)
            return sinRadius > 0 ? .intensity / (Math.ConstF32.Pi * sinRadius * sinRadius) : 0
        }
    }

    // Returns the intensity that gives a rect or disk light one candela along its axis, zero without
    // area, and one for the other kinds, whose intensity is in candela or lux.
    internal mtd const luminancePerCandela()->f32
    {
        if .kind != .Rect and .kind != .Disk
        {
            return 1
        }

        let result = 1 / .area()
        return Math.isFinite(result) ? result : 0
    }

    // Returns the flux in lumens of one unit of intensity of the light's kind and shape.
    internal mtd const powerPerIntensity()->f32
    {
        switch .kind
        {
        case .Point, .Tube: return 4 * Math.ConstF32.Pi
        case .Spot:         return 2 * Math.ConstF32.Pi * (1 - Math.cos(.outerConeAngle.radians))
        case .Rect, .Disk:  return Math.ConstF32.Pi * .area() * (.twoSided ? 2 : 1)
        default:            return 0
        }
    }
}
