#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

private const SerializeInstanceRenderDataFortnite = 11_s32
private const SerializeInstanceRenderDataEditor   = 24_s32
private const InstanceEditableWhenInherited       = 115_s32
private const MeshPaintTextureUsesEditorOnly      = 166_s32

func isInstancedMesh(kind: string)->bool
{
    return kind == "InstancedStaticMeshComponent" or
           kind == "HierarchicalInstancedStaticMeshComponent" or
           kind == "FoliageInstancedStaticMeshComponent"
}

// Unreal assigns these values in source order before visibility sorting.
func instanceRandomValues(seed: u32, count: u64)->Array!{f32}
{
    var values: Array!{f32}
    if seed
    {
        var state = cast(u64, seed)
        values.reserve(count)
        for _ in count
        {
            state = (state * 196314165 + 907633515) & 0xFFFF_FFFF
            values.add(cast(f32, state >> 9) / 8388608.0)
        }
    }

    return #move values
}

// Returns the placements of the instanced mesh component `object`.
//
// `inherited` becomes true when the component leaves them to the template of its Blueprint.
func readMeshInstances(package: *const Package, object: ObjectExport, maximum: u32, endDistance: maybe *f32 = null, seed: maybe *u32 = null,
                       inherited: maybe *bool = null)->Array!{Transform3} fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    var inlineInstances: Array!{Transform3}
    var savesBounds = false
    while try package.readProperty(ref reader, ref property)
    {
        let name = package.name(property.nameIndex)
        if name == "bComputeBoundsOnceForGame"
        {
            savesBounds = property.truth
        }
        else if name == "InstancingRandomSeed" and seed
        {
            var field = Archive{bytes: property.data}
            deref seed = try field.number!{u32}()
        }
        else if name == "InstanceEndCullDistance" and endDistance
        {
            var field = Archive{bytes: property.data}
            deref endDistance = cast(f32, Math.max(try field.number!{s32}(), 0)) * 0.01
        }
        else if name == "PerInstanceSMData"
        {
            var field = Archive{bytes: property.data}
            let count = try field.count(maximum)
            if not count
            {
                return {}
            }

            let size = (field.bytes.count - field.offset) / count
            if (size == 64 or size == 128) and field.offset + size * count == field.bytes.count
            {
                inlineInstances = try readInstanceMatrices(ref field, count, size == 128)
            }
        }
    }

    if not inlineInstances.isEmpty()
    {
        return #move inlineInstances
    }

    try package.readSceneComponentHeader(ref reader, savesBounds)
    let lods = try reader.count(16)
    for _ in lods
    {
        let globalFlags = try reader.number!{u8}()
        let classFlags  = try reader.number!{u8}()
        if not (globalFlags & 2)
        {
            try reader.skip(16)     // MapBuildDataId.
        }

        if not (classFlags & 1) and (try reader.number!{u8}()) != 0
        {
            fail UnsupportedFormatError{"Unreal instanced mesh carries per-component override vertex colors."}
        }

        if not (globalFlags & 1) and (try reader.number!{u32}()) != 0
        {
            fail UnsupportedFormatError{"Unreal instanced mesh carries per-component painted vertices."}
        }
    }

    if package.fortniteVersion >= MeshPaintTextureUsesEditorOnly and (try reader.number!{u32}()) != 0
    {
        fail UnsupportedFormatError{"Cooked Unreal mesh paint is unsupported."}
    }

    if (package.fortniteVersion >= SerializeInstanceRenderDataFortnite or
        package.editorVersion >= SerializeInstanceRenderDataEditor) and (try reader.number!{u32}()) != 0
    {
        fail UnsupportedFormatError{"Cooked Unreal mesh instances are unsupported."}
    }

    if package.fortniteVersion >= InstanceEditableWhenInherited
    {
        let saved = try reader.number!{u32}()
        if not saved
        {
            if inherited
            {
                deref inherited = true
            }

            return {}
        }

        if saved != 1
        {
            fail InvalidFormatError{"Invalid Unreal instance data flag."}
        }
    }

    let size  = try reader.number!{u32}()
    let count = try reader.count(maximum)
    if size != 64 and size != 128
    {
        fail UnsupportedFormatError{"Unsupported Unreal instance transform layout."}
    }

    // Keep trailing custom floats and the hierarchical cluster tree out of the matrix reader.
    var matrices = Archive{bytes: try reader.read(cast(u64, size) * count)}
    return try readInstanceMatrices(ref matrices, count, size == 128)
}

private func readInstanceMatrices(reader: *Archive, count: u32, wide: bool)->Array!{Transform3} fail
{
    var result: #returntype
    const Axes = [0_u32, 2, 1, 3]
    result.reserve(count)
    for index in count
    {
        if index % 4096 == 0
        {
            try checkCancellation()
        }

        var matrix: Matrix4x4
        for row in 4
        {
            for col in 4
            {
                let value = wide ? cast(f32, try reader.float64()) : try reader.float32()
                if not Math.isFinite(value)
                {
                    fail InvalidFormatError{"Non-finite Unreal instance transform."}
                }

                matrix.m[Axes[row], Axes[col]] = value
            }
        }

        if Math.abs(matrix.m[0, 3]) > 1e-5 or
           Math.abs(matrix.m[1, 3]) > 1e-5 or
           Math.abs(matrix.m[2, 3]) > 1e-5 or
           Math.abs(matrix.m[3, 3] - 1) > 1e-5
        {
            fail InvalidFormatError{"Invalid Unreal instance transform matrix."}
        }

        let axes = [Vector3{matrix.m[0, 0], matrix.m[0, 1], matrix.m[0, 2]},
                    Vector3{matrix.m[1, 0], matrix.m[1, 1], matrix.m[1, 2]},
                    Vector3{matrix.m[2, 0], matrix.m[2, 1], matrix.m[2, 2]}]
        var scale = Vector3{axes[0].length(), axes[1].length(), axes[2].length()}
        if scale.x < 1e-8 or scale.y < 1e-8 or scale.z < 1e-8
        {
            continue
        }

        var x = axes[0] / scale.x
        let y = axes[1] / scale.y
        let z = axes[2] / scale.z
        if Math.abs(x.dot(y)) > 1e-3 or Math.abs(x.dot(z)) > 1e-3 or Math.abs(y.dot(z)) > 1e-3
        {
            fail UnsupportedFormatError{"Unreal instance has a sheared transform."}
        }

        if x.cross(y).dot(z) < 0
        {
            x       = -x
            scale.x = -scale.x
        }

        let aim      = Quaternion.fromToRotation({1, 0, 0}, x)
        let aimY     = aim.rotate({0, 1, 0})
        let angle    = Math.atan2(x.dot(aimY.cross(y)), aimY.dot(y))
        let rotation = Quaternion.fromAxisAngle(x, angle).multiply(aim).normalized()
        result.add({{matrix.m[3, 0] * 0.01, matrix.m[3, 1] * 0.01, matrix.m[3, 2] * 0.01}, rotation, scale})
    }

    return #move result
}
