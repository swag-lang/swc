#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const MaximumSkeletalSections = 256_u32
private const MaximumSkeletonBones    = 1024_u32
private const SkeletalEditorModelVersion = 1004_u32
private const EditorVertexGeometryBytes = 88_u64
private const EditorBoneInfluences       = 12_u32
private const SkeletalEditorStreamVersion = 59_s32
private const EditorTextureCoords       = 4_u32
private const RemoveEnableClothLod       = 18_s32
private const SkeletalMeshBuildRefactor = 37_s32
private const IncreasedSkinPrecision   = 90_s32
private const ClothingMappingLods     = 15_s32
private const EditorLodStripFlags      = 22_s32
private const NormalFloatPrecision     = 26_s32
private const MaterialOverlaySlot      = 196_s32

private struct SkeletalSection
{
    mesh:        Prism.Primitive
    material:    u32
    firstIndex:  u32
    indexCount:  u32
    firstVertex: u32
    disabled:    bool
}

// Reads LOD 0 from the serialized editor model. Its vertices are already in the
// reference pose, so there is no need to evaluate animations or skin weights.
func readSkeletalMesh(package: *const Package, object: ObjectExport)->ImportedMesh fail
{
    if package.version < SkeletalEditorModelVersion or package.skeletalVersion != RemoveEnableClothLod or
       package.editorVersion < SkeletalMeshBuildRefactor or package.mainStreamVersion < SkeletalEditorStreamVersion or
       package.releaseStreamVersion < ClothingMappingLods or package.fortniteVersion < EditorLodStripFlags or
       package.renderingVersion < NormalFloatPrecision
    {
        fail UnsupportedFormatError{"Unsupported Unreal skeletal editor model layout."}
    }

    var reader = try package.objectData(object)
    try package.skipObjectProperties(ref reader)
    try readSkeletalStripFlags(ref reader)
    try reader.skip(56)     // Imported bounds in double precision.
    var result = ImportedMesh{geometry: .ReferencePose}
    result.mesh.name = String.from(package.name(object.nameIndex))
    for _ in (try reader.count(4096))
    {
        var material = StaticMaterialSlot{reference: try reader.number!{s32}()}
        material.name = try package.readNumberedName(ref reader)
        if try readSkeletalFlag(ref reader)
        {
            material.imported = try package.readNumberedName(ref reader)
        }

        try reader.skip(24)     // UV channel densities.
        if package.fortniteVersion >= MaterialOverlaySlot
        {
            try reader.skip(4)     // Overlay material reference.
        }

        result.materials.add(#move material)
    }

    try skipSkeletalReferencePose(package, ref reader)
    try readSkeletalStripFlags(ref reader)
    if not (try reader.count(32))
    {
        fail UnsupportedFormatError{"The Unreal skeletal editor model has no LOD 0."}
    }

    try readSkeletalStripFlags(ref reader)
    var sections: Array!{SkeletalSection}
    var vertices = 0_u32
    let weightBytes = package.mainStreamVersion >= IncreasedSkinPrecision ? 2_u64 : 1_u64
    let skinBytes = cast(u64, EditorBoneInfluences) * (2 + weightBytes)
    for _ in (try reader.count(MaximumSkeletalSections))
    {
        try checkCancellation()
        var section = try readSkeletalSection(ref reader, MaximumMeshElements - vertices, skinBytes)
        vertices += cast(u32, section.mesh.positions.count)
        sections.add(#move section)
    }

    // User-section overrides are followed by the editor index array for the whole LOD.
    for _ in (try reader.count(MaximumSkeletalSections))
    {
        try reader.skip(4)     // Section index.
        let flags = try reader.number!{u16}()
        if not (flags & 1)
        {
            try reader.skip(43)     // Rendering flags, reduction limit and cloth reference.
        }
    }

    let indices = try reader.count(MaximumMeshElements * 3)
    let buffer  = try reader.read(cast(u64, indices) * 4)
    for ref section in sections where not section.disabled and section.indexCount
    {
        if section.firstIndex > indices or section.indexCount > indices - section.firstIndex
        {
            fail InvalidFormatError{"An Unreal skeletal section extends beyond its index buffer."}
        }

        var data = Archive{bytes: buffer, offset: cast(u64, section.firstIndex) * 4}
        for _ in section.indexCount
        {
            let index = try data.number!{u32}()
            if index < section.firstVertex or index - section.firstVertex >= section.mesh.positions.count
            {
                fail InvalidFormatError{"An Unreal skeletal triangle references a vertex outside its section."}
            }

            section.mesh.indices.add(index - section.firstVertex)
        }

        result.mesh.primitives.add(#move section.mesh)
        result.slots.add(section.material)
    }

    if result.mesh.primitives.isEmpty()
    {
        fail UnsupportedFormatError{"The Unreal skeletal editor model has no visible reference-pose geometry."}
    }

    return #move result
}

private func readSkeletalStripFlags(reader: *Archive) fail
{
    if (try reader.number!{u16}()) & 3
    {
        fail UnsupportedFormatError{"The Unreal skeletal model omits its editor geometry."}
    }
}

private func readSkeletalFlag(reader: *Archive)->bool fail
{
    return (try reader.count(1)) != 0
}

private func skipSkeletalReferencePose(package: *const Package, reader: *Archive) fail
{
    let bones = try reader.count(MaximumSkeletonBones)
    if not bones
    {
        fail UnsupportedFormatError{"The Unreal skeletal editor model has no reference bones."}
    }

    for index in bones
    {
        discard try package.readNumberedName(reader)
        let parent = try reader.number!{s32}()
        if parent < -1 or parent >= cast(s32, index)
        {
            fail InvalidFormatError{"Invalid Unreal reference skeleton hierarchy."}
        }

        discard try reader.text()     // Original import name.
    }

    if (try reader.count(MaximumSkeletonBones)) != bones
    {
        fail InvalidFormatError{"The Unreal reference pose does not match its skeleton."}
    }

    try reader.skip(cast(u64, bones) * 80)     // Double-precision transforms.
    let names = try reader.count(MaximumSkeletonBones)
    try reader.skip(cast(u64, names) * 12)     // Bone names and indices.
}

private func readSkeletalSection(reader: *Archive, maximumVertices: u32, skinBytes: u64)->SkeletalSection fail
{
    var result: SkeletalSection
    try readSkeletalStripFlags(reader)
    result.material   = try reader.number!{u16}()
    result.firstIndex = try reader.number!{u32}()
    result.indexCount = (try reader.count(MaximumMeshElements)) * 3
    try reader.skip(13)     // Tangent regeneration, vertex color mask, shadow and ray-tracing flags.
    result.firstVertex = try reader.number!{u32}()
    let count = try reader.count(maximumVertices)
    var vertices = Archive{bytes: try reader.read(cast(u64, count) * (EditorVertexGeometryBytes + skinBytes))}
    result.mesh.texCoordSets.resize(EditorTextureCoords)
    for index in count
    {
        if index % 1024 == 0
        {
            try checkCancellation()
        }

        result.mesh.positions.add(prismMeshVector(try readMeshVector(ref vertices), 0.01))
        try vertices.skip(24)     // Tangent and binormal.
        result.mesh.normals.add(prismMeshVector(try readMeshVector(ref vertices), 1).normalizedOrZero())
        try vertices.skip(4)      // Normal's handedness.
        for ref coordinates in result.mesh.texCoordSets
        {
            let uv = Vector2{try vertices.float32(), try vertices.float32()}
            if not uv.isFinite()
            {
                fail InvalidFormatError{"An Unreal skeletal mesh has non-finite texture coordinates."}
            }

            coordinates.add(uv)
        }

        let color = try vertices.number!{u32}()
        if color != Swag.U32.Max and result.mesh.colors.isEmpty()
        {
            result.mesh.colors.resize(index)
            Slice.fill(result.mesh.colors.toSlice(), Vector4{1, 1, 1, 1})
        }

        if not result.mesh.colors.isEmpty() or color != Swag.U32.Max
        {
            result.mesh.colors.add({cast(f32, (color >> 16) & 255) / 255,
                                    cast(f32, (color >> 8) & 255) / 255,
                                    cast(f32, color & 255) / 255, cast(f32, color >> 24) / 255})
        }

        try vertices.skip(skinBytes)     // The 16-bit bone indices and serialized weights are separate arrays.
    }

    discard try readSkeletalFlag(reader)     // Bone-map index width used for render data.
    let bones = try reader.count(MaximumSkeletonBones)
    try reader.skip(cast(u64, bones) * 2)
    if (try reader.count(MaximumMeshElements)) != count
    {
        fail InvalidFormatError{"The Unreal skeletal section has inconsistent vertex counts."}
    }

    discard try reader.count(EditorBoneInfluences)     // Maximum influences.
    for _ in (try reader.count(32))
    {
        let cloth = try reader.count(MaximumMeshElements)
        try reader.skip(cast(u64, cloth) * 64)
    }

    try reader.skip(22)     // Cloth asset index and reference.
    for _ in (try reader.count(MaximumMeshElements))
    {
        try reader.skip(4)
        let overlapping = try reader.count(MaximumMeshElements)
        try reader.skip(cast(u64, overlapping) * 4)
    }

    result.disabled = try readSkeletalFlag(reader)
    try reader.skip(12)     // Reduction limit, source section and parent section.
    return #move result
}
