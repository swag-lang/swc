#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Core.Errors, Viewers.Model.Unreal

// An editor skeletal model with one source LOD. The section has a nonzero base
// vertex so the reader has to localize its indices before drawing.
func skeletalTrianglePackage(lastIndex = 6_u32, version = 1017_u32)->Package
{
    let legacyEditor   = version < 1011
    let compactWeights = version < 1009
    var package = Package{version: version, renderingVersion: 49, editorVersion: 40,
                          skeletalVersion: 18, mainStreamVersion: compactWeights ? 88 : 121,
                          releaseStreamVersion: 56, fortniteVersion: legacyEditor ? 111 : 207}
    for name in ["None", "SkeletalMesh", "Example", "root", "Surface"]
    {
        package.names.add(String.from(name))
    }

    if not legacyEditor
    {
        package.data.add(0)                 // Object property flags.
    }
    package.data.addLittleEndian(0_u64)     // End of properties.
    package.data.addLittleEndian(0_u32)     // Object GUID flag.
    package.data.resize(package.data.count + 58)     // Strip flags and imported bounds.
    for word in [1_u32, 0, 4, 0, 0]        // One material with no imported slot name.
    {
        package.data.addLittleEndian(word)
    }

    package.data.resize(package.data.count + 24)     // UV densities.
    if not legacyEditor
    {
        package.data.addLittleEndian(0_u32)            // Overlay material reference.
    }
    for word in [1_u32, 3, 0, Swag.U32.Max, 5]
    {
        package.data.addLittleEndian(word)
    }

    package.data.add(cast([..] const u8, "root"))
    package.data.add(0)
    package.data.addLittleEndian(1_u32)     // Pose count.
    package.data.resize(package.data.count + 80)
    for word in [1_u32, 3, 0, 0]           // Bone name map.
    {
        package.data.addLittleEndian(word)
    }

    package.data.addLittleEndian(0_u16)     // Model strip flags.
    package.data.addLittleEndian(1_u32)     // One LOD.
    package.data.addLittleEndian(0_u16)     // LOD strip flags.
    package.data.addLittleEndian(1_u32)     // One section.
    package.data.addLittleEndian(0_u32)     // Section strip flags and material slot, both 16-bit.
    package.data.addLittleEndian(0_u32)     // First triangle index.
    package.data.addLittleEndian(1_u32)     // One triangle.
    package.data.resize(package.data.count + 13)
    package.data.addLittleEndian(4_u32)     // Section's base vertex within the LOD.
    package.data.addLittleEndian(3_u32)
    for point in [Vector3.Zero, {100, 0, 0}, {0, 120, 0}]
    {
        for value in [point.x, point.y, point.z]
        {
            package.data.addLittleEndian(value)
        }

        package.data.resize(package.data.count + 24)     // Tangent and binormal.
        for value in [0_f32, 0, 1, 1]
        {
            package.data.addLittleEndian(value)
        }

        package.data.resize(package.data.count + 32)     // UV coordinates.
        package.data.addLittleEndian(Swag.U32.Max)       // White vertex color.
        package.data.resize(package.data.count + (compactWeights ? 36 : 48))     // Skin weights and indices.
    }

    for word in [0_u32, 1]
    {
        package.data.addLittleEndian(word)               // Index width and bone-map length.
    }

    package.data.addLittleEndian(0_u16)
    for word in [3_u32, 1, 0]
    {
        package.data.addLittleEndian(word)               // Vertex and influence counts, no cloth LODs.
    }

    package.data.resize(package.data.count + 22)
    for word in [0_u32, 0, 0, 0, 0, 0, 3, 4, 5, lastIndex]
    {
        package.data.addLittleEndian(word)               // Section metadata, followed by LOD indices.
    }

    package.imports.add({outer: 0, nameIndex: 1})
    package.exports.add({classIndex: -1, nameIndex: 2, size: package.data.count})
    return #move package
}

#test
{
    for version in [1004_u32, 1008, 1009, 1017]
    {
        let package   = skeletalTrianglePackage(version: version)
        let imported  = expect readMesh(ref package, 0)
        let primitive = ref imported.mesh.primitives[0]
        Swag.require(imported.geometry == .ReferencePose)
        Swag.require(imported.materials[0].name == "Surface")
        Swag.require(primitive.positions[2].distanceTo({0, 0, 1.2}) < 1e-5)
        Swag.require(primitive.normals[0] == Vector3{0, 1, 0})
        Swag.require(Slice.equals(primitive.indices.toSlice(), [0_u32, 1, 2]))
    }

    let malformed = skeletalTrianglePackage(lastIndex: 7)
    discard catch readMesh(ref malformed, 0) as error
    {
        Swag.require(error is InvalidFormatError)
        return
    }

    Swag.require(false)
}
