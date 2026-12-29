#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A material variant index that names no variant: every primitive keeps its own material.
const NoVariant = Swag.U32.Max

// A material index that selects the default material.
const NoMaterial = Swag.U32.Max

// Selects the material of a primitive when a material variant is active, after the glTF
// `KHR_materials_variants` extension.
struct VariantMaterial
{
    public
    {
        variant:  u32     // Index in [[Prism.Scene.variants]].
        material: u32     // Index in [[Prism.Scene.materials]] used while `variant` is active.
    }
}

// The joints that move one vertex and how much each one does, for four joints per vertex.
//
// A set is the pair of glTF attributes `JOINTS_n` and `WEIGHTS_n`. Joint indices are positions in
// [[Prism.Skin.joints]] of the skin of the node that places the mesh. The weights of all the sets
// of a vertex add up to one.
struct SkinInfluences
{
    public
    {
        joints:  Array!{u16}         // Four joint indices per vertex.
        weights: Array!{Vector4}     // Weight of each of the four joints, per vertex.
    }
}

// Offsets that one morph target adds to the vertices of a primitive, scaled by its weight.
//
// Each array is empty or holds one offset per vertex. A tangent offset changes the XYZ part of the
// tangent; the bitangent sign is not morphed.
struct MorphTarget
{
    public
    {
        positions: Array!{Vector3}     // Position offsets.
        normals:   Array!{Vector3}     // Normal offsets.
        tangents:  Array!{Vector3}     // Tangent offsets.
    }
}

impl MorphTarget
{
    // Returns the box of the position offsets, empty when the target moves no position.
    mtd const positionBounds()->Bounds
    {
        var result: #returntype
        for offset in .positions
        {
            result.add(offset)
        }

        return result
    }
}

// One indexed triangle list drawn with one material.
//
// Every attribute array is empty or holds one element per vertex. `positions` is never empty in
// an imported scene. `texCoordSets` holds one array per texture coordinate set, indexed like the
// `texCoord` of a [[Prism.TextureRef]]; a set that no material reads can be left empty.
//
// Attributes are stored as 32-bit floats whatever their encoding in the source file: quantized
// attributes are decoded at import. Compact GPU vertex formats are a renderer decision, made
// when geometry is prepared for drawing or streaming, not a property of the scene.
//
// Missing normals are computed by the renderer from the faces. Missing tangents are generated
// with MikkTSpace by [[Prism.Primitive.generateTangents]], which importers call for the
// primitives whose material reads a tangent frame. As in glTF, the bitangent of a vertex is the
// cross product of its normal and tangent, multiplied by the tangent's W.
//
// A skinned primitive has one or more [[Prism.SkinInfluences]] sets, and a morphed one has
// [[Prism.MorphTarget]] offsets: the deformed vertex is the vertex plus the weighted sum of the
// target offsets, then blended by its joints. Every primitive of a mesh has the same number of
// targets, weighted by [[Prism.Mesh.weights]] unless the node gives its own.
//
// A primitive whose geometry the importer left in its files ([[Prism.ImportOptions.deferMeshBuffers]])
// has empty vertex arrays and indices, and `deferred` says where its geometry is read; a renderer
// streams it.
struct Primitive
{
    public
    {
        positions:    Array!{Vector3}             // Vertex positions in the node's local space.
        normals:      Array!{Vector3}             // Unit vertex normals, or empty.
        tangents:     Array!{Vector4}             // Unit tangents in XYZ and a bitangent sign of 1 or -1 in W, or empty.
        texCoordSets: Array!{Array!{Vector2}}     // Texture coordinate sets, each empty or one per vertex.
        colors:       Array!{Vector4}             // Linear vertex colors that multiply the base color, or empty.
        indices:      Array!{u32}                 // Three vertex indices per triangle.
        material:     u32 = NoMaterial            // Index in [[Prism.Scene.materials]], or `NoMaterial`.
        variants:     Array!{VariantMaterial}     // Materials that replace `material` under a variant.
        influences:   Array!{SkinInfluences}      // Joint influence sets of a skinned primitive, or empty.
        targets:      Array!{MorphTarget}         // Morph targets, or empty.
        deferred:     PrimitiveFile               // Where the geometry is read when the importer left it in its files; empty otherwise.
    }
}

impl Primitive
{
    // Returns the number of triangles in `indices`; those of deferred geometry are in
    // [[Prism.PrimitiveFile.indexCount]].
    mtd const triangleCount()->u64 => .indices.count / 3

    // Returns the texture coordinates of set `set`, empty when the primitive has none.
    mtd const texCoords(set: u32 = 0)->[..] const Vector2
    {
        if set >= .texCoordSets.count
        {
            return []
        }

        return .texCoordSets[set].toSlice()
    }

    // Returns the material drawn while `variant` is active, `material` when no mapping names it.
    mtd const materialFor(variant: u32)->u32 => variantMaterial(.variants.toSlice(), variant, .material)

    // Returns the box of the vertex positions in local space, the one the file gives for a
    // deferred primitive.
    mtd const bounds()->Bounds
    {
        if not .deferred.isEmpty()
        {
            return .deferred.bounds
        }

        var result: #returntype
        for position in .positions
        {
            result.add(position)
        }

        return result
    }
}

// Peak offsets of the two bands of mesh wind, in mesh units before instance scaling.
struct MeshWind
{
    public
    {
        branchBend:  f32     // Maximum bend at the crown.
        leafFlutter: f32     // Maximum additional flutter, fading in from the canopy base.
    }
}

internal impl MeshWind
{
    mtd const isValid()->bool
        => Math.isFinite((.branchBend + .leafFlutter) * 2) and .branchBend >= 0 and .leafFlutter >= 0
}

// A named group of primitives that one or more nodes place in the scene.
//
// `primitives` holds its triangles, and `marks` the points and the lines drawn with them.
struct Mesh
{
    public
    {
        name:       String                // Name given by the source file, possibly empty.
        primitives: Array!{Primitive}     // Parts of the mesh, one per material.
        weights:    Array!{f32}           // Default morph target weights, one per target, or empty for zeros.
        wind:       MeshWind              // Peak offsets of its GPU vertex wind, zero for rigid geometry.
        marks:      Array!{MarkSet}       // Points and line segments of the mesh, or empty.
    }
}

impl Mesh
{
    // Returns the number of morph targets of every primitive.
    mtd const targetCount()->u64 => .primitives.isEmpty() ? 0 : .primitives[0].targets.count

    // Accumulates position deltas across primitives sharing each target.
    internal mtd const addMorphTargetBounds(boxes: [..] Bounds)
    {
        for primitive in .primitives
        {
            for target, index in primitive.targets
            {
                let offsets = target.positionBounds()
                if offsets.isEmpty()
                {
                    // A normal- or tangent-only target leaves these vertices at rest.
                    boxes[index].add(Vector3.Zero)
                }
                else
                {
                    boxes[index].add(offsets)
                }
            }
        }
    }

    // Returns whether a primitive has joint influences.
    mtd const isSkinned()->bool
    {
        for primitive in .primitives where not primitive.influences.isEmpty()
        {
            return true
        }

        return false
    }

    // Returns the box of all primitives and marks in local space.
    mtd const bounds()->Bounds
    {
        var result: #returntype
        for primitive in .primitives
        {
            result.add(primitive.bounds())
        }

        for ref marks in .marks
        {
            result.add(marks.bounds())
        }

        return result
    }
}
