#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// What a [[Prism.MarkSet]] draws.
enum MarkKind
{
    Points     // One round point per index.
    Lines      // One segment per pair of indices.
}

// What the size of a [[Prism.MarkSet]] measures.
enum MarkUnit
{
    Pixels     // Pixels of the display: marks keep their size at every distance.
    Scene      // Units of the world: marks shrink with distance, and never get thinner than a pixel.
}

// The points or the line segments of a mesh drawn with one material: what a file holds beside its
// triangles, such as a point cloud, the edges of a CAD part or a measured path.
//
// Marks face the screen and have no surface. They show the base color of their material multiplied
// by their colors, plus its emission unless it is unlit, and no light, texture, fog or reflection
// changes them. The scene hides them and they hide what is behind them, except those of a blended
// material, which hide nothing. They cast no shadow, and rays do not see them.
//
// They belong to a [[Prism.Mesh]]: they follow its nodes, are hidden with them, follow the material
// variants and the animated materials, and [[Prism.Renderer.renderPicking]] picks them within
// a few pixels. Skins and morph targets do not deform them.
struct MarkSet
{
    public
    {
        kind:      MarkKind                    // Whether the indices make points or segments.
        positions: Array!{Vector3}             // Positions in the node's local space.
        colors:    Array!{Vector4}             // Linear colors that multiply the base color, one per position or none. The marks keep the part from 0 to 1.
        indices:   Array!{u32}                 // One index per point or two per segment. Empty for points when every position is one.
        size:      f32                         // Diameter of the points or width of the lines, zero for the default of the kind in pixels.
        unit:      MarkUnit                    // What `size` measures.
        material:  u32 = NoMaterial            // Index in [[Prism.Scene.materials]], or `NoMaterial`.
        variants:  Array!{VariantMaterial}     // Materials that replace `material` under a variant.
    }
}

impl MarkSet
{
    // Diameter of a point that gives none, in pixels.
    const PointSize: f32 = 3

    // Width of a line that gives none, in pixels.
    const LineWidth: f32 = 1.5

    // Returns the number of points or segments.
    mtd const count()->u64
    {
        switch .kind
        {
        case .Points: return .indices.isEmpty() ? .positions.count : .indices.count
        case .Lines:  return .indices.count / 2
        }
    }

    // Returns the material drawn while `variant` is active, `material` when no mapping names it.
    mtd const materialFor(variant: u32)->u32 => variantMaterial(.variants.toSlice(), variant, .material)

    // Returns the box of the positions in local space.
    mtd const bounds()->Bounds
    {
        var result: #returntype
        for position in .positions
        {
            result.add(position)
        }

        return result
    }
}

// Returns the material that `variants` maps `variant` to, or `material` when no mapping names it.
internal func variantMaterial(variants: [..] const VariantMaterial, variant, material: u32)->u32
{
    for mapping in variants where mapping.variant == variant
    {
        return mapping.material
    }

    return material
}
