#global public

using Core, Core.Math

// A light index that names no light.
const NoLight = Swag.U32.Max

// The shape of the light a [[Prism.Light]] emits.
enum LightKind
{
    Directional     // Parallel rays along the node's -Z axis, as from the sun.
    Point           // Light in every direction from the node's origin.
    Spot            // A cone of light from the node's origin around its -Z axis.
}

// A punctual light, after the glTF `KHR_lights_punctual` extension.
//
// A node places the light: it shines from the node's origin and along its -Z axis. Intensity is
// in lux (lumens per square meter) for a directional light and in candela (lumens per steradian)
// for point and spot lights, which fade with the inverse square of the distance.
struct Light
{
    public
    {
        name:           String                                              // Name given by the source file, possibly empty.
        kind:           LightKind = .Point                                  // Shape of the emitted light.
        color:          Vector3 = {1, 1, 1}                                 // Linear color.
        intensity:      f32 = 1                                             // Brightness in lux or candela, by `kind`.
        range:          f32                                                 // Distance where a point or spot light ends, 0 for no end.
        innerConeAngle: Angle                                               // Angle from the spot axis where the falloff starts.
        outerConeAngle: Angle = Angle.fromRadians(Math.ConstF32.Pi / 4)     // Angle from the spot axis where the light ends.
    }
}
