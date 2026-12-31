#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A skin index that names no skin.
const NoSkin = Swag.U32.Max

// An animation index that names no animation.
const NoAnimation = Swag.U32.Max

// How an [[Prism.AnimationSampler]] fills the time between two keyframes, after glTF.
enum Interpolation
{
    Linear          // Straight-line blend; spherical for rotations.
    Step            // The value of the earlier keyframe, held until the next one.
    CubicSpline     // Cubic Hermite spline through the values, with an in and out tangent per keyframe.
}

// The kind of scene object an [[Prism.AnimationChannel]] animates.
enum AnimationTarget
{
    Node         // An entry of [[Prism.Scene.nodes]].
    Material     // An entry of [[Prism.Scene.materials]].
    Light        // An entry of [[Prism.Scene.lights]].
    Camera       // An entry of [[Prism.Scene.cameras]].
    Environment  // The scene's environment, with target index zero.
}

// The property that an [[Prism.AnimationChannel]] drives.
//
// Every property belongs to one kind of object, which [[Prism.AnimationPath.target]] returns, and
// takes a fixed count of numbers, which [[Prism.AnimationPath.components]] returns. Angles are in
// radians. The other units are those of the field the property names.
enum AnimationPath
{
    Translation     // [[Prism.Node.translation]], three values.
    Rotation        // [[Prism.Node.rotation]], four values as X, Y, Z and W.
    Scale           // [[Prism.Node.scale]], three values.
    Weights         // The morph target weights of the node's mesh, one value per target.
    Visibility      // [[Prism.Node.visible]], one value: zero hides the node and those under it. Never interpolated.

    BaseColor                       // [[Prism.Material.baseColor]], four values: color, then opacity.
    Metallic                        // [[Prism.Material.metallic]].
    Roughness                       // [[Prism.Material.roughness]].
    NormalScale                     // [[Prism.Material.normalScale]].
    OcclusionStrength               // [[Prism.Material.occlusionStrength]].
    Emissive                        // [[Prism.Material.emissive]], three values.
    EmissiveStrength                // [[Prism.Material.emissiveStrength]].
    AlphaCutoff                     // [[Prism.Material.alphaCutoff]].
    Ior                             // [[Prism.Material.ior]].
    Specular                        // [[Prism.SpecularParameters.factor]].
    SpecularColor                   // [[Prism.SpecularParameters.color]], three values.
    Clearcoat                       // [[Prism.ClearcoatParameters.factor]].
    ClearcoatRoughness              // [[Prism.ClearcoatParameters.roughness]].
    ClearcoatNormalScale            // [[Prism.ClearcoatParameters.normalScale]].
    SheenColor                      // [[Prism.SheenParameters.color]], three values.
    SheenRoughness                  // [[Prism.SheenParameters.roughness]].
    Transmission                    // [[Prism.Material.transmission]].
    Thickness                       // [[Prism.VolumeParameters.thickness]].
    AttenuationDistance             // [[Prism.VolumeParameters.attenuationDistance]].
    AttenuationColor                // [[Prism.VolumeParameters.attenuationColor]], three values.
    Iridescence                     // [[Prism.IridescenceParameters.factor]].
    IridescenceIor                  // [[Prism.IridescenceParameters.ior]].
    IridescenceThicknessMinimum     // [[Prism.IridescenceParameters.thicknessMinimum]].
    IridescenceThicknessMaximum     // [[Prism.IridescenceParameters.thicknessMaximum]].
    AnisotropyStrength              // [[Prism.AnisotropyParameters.strength]].
    AnisotropyRotation              // [[Prism.AnisotropyParameters.rotation]].
    Dispersion                      // [[Prism.Material.dispersion]].
    DiffuseTransmission             // [[Prism.DiffuseTransmissionParameters.factor]].
    DiffuseTransmissionColor        // [[Prism.DiffuseTransmissionParameters.color]], three values.
    TextureOffset                   // [[Prism.TextureTransform.offset]] of one texture slot, two values.
    TextureRotation                 // [[Prism.TextureTransform.rotation]] of one texture slot.
    TextureScale                    // [[Prism.TextureTransform.scale]] of one texture slot, two values.

    LightColor          // [[Prism.Light.color]], three values.
    LightIntensity      // [[Prism.Light.intensity]].
    LightRange          // [[Prism.Light.range]].
    InnerConeAngle      // [[Prism.Light.innerConeAngle]].
    OuterConeAngle      // [[Prism.Light.outerConeAngle]].
    LightRadius         // [[Prism.Light.radius]].
    LightLength         // [[Prism.Light.length]].
    LightWidth          // [[Prism.Light.width]].
    LightHeight         // [[Prism.Light.height]].
    AngularDiameter     // [[Prism.Light.angularDiameter]].

    VerticalFov      // [[Prism.Camera.verticalFov]].
    CameraAspect     // [[Prism.Camera.aspect]].
    NearPlane        // [[Prism.Camera.nearPlane]].
    FarPlane         // [[Prism.Camera.farPlane]].
    XMagnify         // [[Prism.Camera.xMagnify]].
    YMagnify         // [[Prism.Camera.yMagnify]].
    XShift           // [[Prism.Camera.xShift]].
    YShift           // [[Prism.Camera.yShift]].

    EnvironmentIntensity   // [[Prism.Scene.environmentIntensity]].
    MaterialShaderParameter   // One of the eight custom shader parameters of a material.
}

impl AnimationPath
{
    // Returns the kind of object the property belongs to.
    mtd const target()->AnimationTarget
    {
        if me <= .Visibility
        {
            return .Node
        }

        if me <= .TextureScale or me == .MaterialShaderParameter
        {
            return .Material
        }

        if me <= .AngularDiameter
        {
            return .Light
        }

        return me <= .YShift ? .Camera : .Environment
    }

    // Returns how many numbers a value of the property takes, or zero for `Weights`, whose count
    // is the morph target count of the mesh.
    mtd const components()->u32
    {
        switch me
        {
        case .Weights: return 0
        case .Rotation, .BaseColor: return 4

        case .Translation, .Scale, .Emissive, .SpecularColor, .SheenColor,
             .AttenuationColor, .DiffuseTransmissionColor, .LightColor:
            return 3

        case .TextureOffset, .TextureScale: return 2
        default: return 1
        }
    }

    // Reports whether the property belongs to one texture slot of a material, which
    // [[Prism.AnimationChannel.slot]] names.
    mtd const isTextureTransform()->bool => me == .TextureOffset or me == .TextureRotation or me == .TextureScale

    // Reports whether the property moves a node: its translation, rotation or scale.
    mtd const isTransform()->bool => me <= .Scale
}

// Keyframes of one animated property: times, and the values reached at those times.
//
// `values` holds `components` numbers per keyframe for `Linear` and `Step`. For `CubicSpline` it
// holds three groups of `components` numbers per keyframe: the in-tangent, the value, then the
// out-tangent. Tangents are in value units per second; evaluation scales them by the time
// between the two keyframes, as glTF defines.
struct AnimationSampler
{
    public
    {
        times:         Array!{f32}     // Keyframe times in seconds, strictly increasing.
        values:        Array!{f32}     // Keyframe values, laid out by `interpolation`.
        components:    u32             // Numbers per value: [[Prism.AnimationPath.components]], or the morph target count.
        interpolation: Interpolation = .Linear     // How values between keyframes are computed.
    }
}

impl AnimationSampler
{
    // Returns the time of the last keyframe, zero without keyframes.
    mtd const duration()->f32 => .times.isEmpty() ? 0 : .times.back()
}

// Drives one property of one scene object with one sampler of the same [[Prism.Animation]].
//
// `path` decides the list that `target` indexes: a node, a material, a light or a camera, see
// [[Prism.AnimationPath.target]].
struct AnimationChannel
{
    public
    {
        target:  u32               // Index of the animated object in the list of its kind, or zero for the environment.
        path:    AnimationPath     // Property of the object.
        sampler: u32               // Index in the samplers of the animation.
        slot:    TextureSlot       // Texture slot whose transform changes; read by the texture transform paths only.
    parameterIndex: u8         // Index from zero through seven for MaterialShaderParameter.
    }
}

impl AnimationChannel
{
    // Reports whether the channel moves node `node` with its translation, rotation or scale.
    mtd const moves(node: u32)->bool => .path.isTransform() and .target == node

    // Reports whether the channel animates property `path` of object `target`.
    mtd const drives(target: u32, path: AnimationPath)->bool => .path == path and .target == target
}

// A clip: properties of nodes, materials, lights and cameras that change together over time,
// after a glTF animation and its `KHR_animation_pointer` extension.
//
// A property that no channel of the clip drives keeps its value from the scene. When several clips
// play together, each property takes the weighted mean of the clips that drive it, completed by
// its value in the scene when their weights add up to less than one. A visibility is never mixed:
// it takes the value that holds at least half of the weight.
struct Animation
{
    public
    {
        name:     String     // Name given by the source file, possibly empty.
        channels: Array!{AnimationChannel}     // Animated properties.
        samplers: Array!{AnimationSampler}     // Keyframes the channels read.
    }
}

impl Animation
{
    // Returns the length of the clip: the last keyframe time of all its samplers.
    mtd const duration()->f32
    {
        var result: f32
        for sampler in .samplers
        {
            result = Math.max(result, sampler.duration())
        }

        return result
    }
}

// Binds a mesh to a hierarchy of joint nodes, so that the mesh deforms as the joints move.
//
// The vertices of a skinned primitive name joints by their position in `joints`, through
// [[Prism.SkinInfluences]]. The matrix that skins a vertex for joint `j` takes it from the bind
// space of the mesh to the joint's space, by `inverseBindMatrices[j]`, then to world space by the
// joint's world transform. The node that places a skinned mesh only decides where the result is
// drawn relative to its own world transform, which cancels out: a skinned mesh follows its joints.
//
// A joint that the imported scene does not hold, possible only for a skin no node of the scene
// uses, is `Swag.U32.Max`; a reader treats its world transform as the identity.
struct Skin
{
    public
    {
        name:     String                 // Name given by the source file, possibly empty.
        joints:   Array!{u32}            // Joint nodes, indices in [[Prism.Scene.nodes]]; see below for absent ones.
        inverseBindMatrices: Array!{Matrix4x4}     // One per joint, for row vectors.
        skeleton: u32 = Swag.U32.Max     // Common root of the joints when the file names one, else `Swag.U32.Max`.
    }
}
