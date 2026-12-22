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

// The property of a node that an [[Prism.AnimationChannel]] drives.
enum AnimationPath
{
    Translation     // [[Prism.Node.translation]], three values.
    Rotation        // [[Prism.Node.rotation]], four values as X, Y, Z and W.
    Scale           // [[Prism.Node.scale]], three values.
    Weights         // The morph target weights of the node's mesh, one value per target.
    Visibility      // [[Prism.Node.visible]], one value: the node and its subtree show from 0.5 up. Meant for `Step`.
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
        components:    u32             // Numbers per value: 1, 3, 4, or the morph target count.
        interpolation: Interpolation = .Linear     // How values between keyframes are computed.
    }
}

impl AnimationSampler
{
    // Returns the time of the last keyframe, zero without keyframes.
    mtd const duration()->f32 => .times.isEmpty() ? 0 : .times.back()
}

// Drives one property of one node with one sampler of the same [[Prism.Animation]].
struct AnimationChannel
{
    public
    {
        node:    u32     // Index in [[Prism.Scene.nodes]].
        path:    AnimationPath     // Property of the node.
        sampler: u32     // Index in the samplers of the animation.
    }
}

// A clip: properties of nodes that change together over time, after a glTF animation.
//
// A node property that no channel of the clip drives keeps its value from the node.
struct Animation
{
    public
    {
        name:     String     // Name given by the source file, possibly empty.
        channels: Array!{AnimationChannel}     // Animated node properties.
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
