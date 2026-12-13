#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// The expected tangents of these meshes are the output of the reference MikkTSpace build the
// Khronos glTF Sample Viewer runs (`mikktspace_bg.wasm` of `@khronosgroup/gltf-viewer` 1.2.0),
// given the meshes unwelded, with the viewer's sign flip of W for glTF.

// Returns a primitive made of `positions`, `normals`, set 0 `texCoords` and `indices`.
func meshPrimitive(positions: [..] const Vector3, normals: [..] const Vector3, texCoords: [..] const Vector2, indices: [..] const u32)->Primitive
{
    var result: #returntype
    result.positions.add(positions)
    result.normals.add(normals)
    result.texCoordSets.resize(1)
    result.texCoordSets[0].add(texCoords)
    result.indices.add(indices)
    return result
}

// Generates the tangents of `source` and checks each corner against `expected`, each corner
// against its source vertex, and the number of vertices after the split.
func requireTangents(source: Primitive, expected: [..] const Vector4, vertexCount: u64)
{
    var primitive = source
    Swag.require(primitive.generateTangents())
    Swag.require(primitive.positions.count == vertexCount)
    Swag.require(primitive.tangents.count == vertexCount)
    Swag.require(primitive.texCoords().count == vertexCount)
    Swag.require(primitive.normals.count == (source.normals.isEmpty() ? 0 : vertexCount))
    Swag.require(primitive.indices.count == expected.count)
    for corner in expected.count
    {
        let vertex = primitive.indices[corner]
        let origin = source.indices[corner]
        Swag.require(primitive.tangents[vertex].isEqualEpsilon(expected[corner], 0.00001))
        Swag.require(primitive.positions[vertex] == source.positions[origin])
        Swag.require(primitive.texCoords()[vertex] == source.texCoords()[origin])
    }
}

// Two quads share a column, the right one mirrored in U: the shared vertices split in two, one
// per mapping orientation, with opposite bitangent signs.
func mirrorStrip()->Primitive
{
    let positions: [6] Vector3 = [{0, 0, 0}, {1, 0, 0}, {2, 0, 0}, {0, 1, 0}, {1, 1, 0}, {2, 1, 0}]
    let normals:   [6] Vector3 = [{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}]
    let texCoords: [6] Vector2 = [{0, 1}, {1, 1}, {0, 1}, {0, 0}, {1, 0}, {0, 0}]
    let indices:   [12] u32    = [0, 1, 4, 0, 4, 3, 1, 2, 5, 1, 5, 4]
    return meshPrimitive(positions, normals, texCoords, indices)
}

const MirrorTangents: [12] Vector4 = [
    {1, 0, 0, 1}, {1, 0, 0, 1}, {1, 0, 0, 1}, {1, 0, 0, 1}, {1, 0, 0, 1}, {1, 0, 0, 1},
    {-1, 0, 0, -1}, {-1, 0, 0, -1}, {-1, 0, 0, -1}, {-1, 0, 0, -1}, {-1, 0, 0, -1}, {-1, 0, 0, -1}]

// A pole and a ring of six vertices on a bump, with polar texture coordinates at irregular
// angles, as a disc or spiral mapping gives: the pole averages faces whose tangents turn all
// around it, by their angles at the pole and not by their texture areas.
func polarCap()->Primitive
{
    let positions: [7] Vector3 = [
        {0, 0.4, 0}, {1, 0, 0}, {0.766044, 0, -0.642788}, {-0.087156, 0, -0.996195},
        {-0.866025, 0, -0.5}, {-0.939693, 0, 0.34202}, {0.34202, 0, 0.939693}]
    let normals: [7] Vector3 = [
        {0, 1, 0}, {0.6, 0.8, 0}, {0.459627, 0.8, -0.385673}, {-0.052293, 0.8, -0.597717},
        {-0.519615, 0.8, -0.3}, {-0.563816, 0.8, 0.205212}, {0.205212, 0.8, 0.563816}]
    let texCoords: [7] Vector2 = [
        {0.5, 0.5}, {0.8, 0.5}, {0.745134, 0.294308}, {0.470367, 0.161294},
        {0.188231, 0.32}, {0.142917, 0.629968}, {0.636808, 0.875877}]
    let indices: [18] u32 = [0, 1, 2, 0, 2, 3, 0, 3, 4, 0, 4, 5, 0, 5, 6, 0, 6, 1]
    return meshPrimitive(positions, normals, texCoords, indices)
}

#test
{
    requireTangents(mirrorStrip(), MirrorTangents, 8)

    let cap: [18] Vector4 = [
        {0.999889, 0, -0.014881, 1}, {0.8, -0.6, 0, 1}, {0.878502, -0.473258, 0.06528, 1},
        {0.999889, 0, -0.014881, 1}, {0.878502, -0.473258, 0.06528, 1}, {0.998378, 0.028378, -0.049364, 1},
        {0.999889, 0, -0.014881, 1}, {0.998378, 0.028378, -0.049364, 1}, {0.849959, 0.519756, -0.086154, 1},
        {0.999889, 0, -0.014881, 1}, {0.849959, 0.519756, -0.086154, 1}, {0.822811, 0.565562, 0.055867, 1},
        {0.999889, 0, -0.014881, 1}, {0.822811, 0.565562, 0.055867, 1}, {0.977835, -0.192046, -0.083408, 1},
        {0.999889, 0, -0.014881, 1}, {0.977835, -0.192046, -0.083408, 1}, {0.8, -0.6, 0, 1}]
    requireTangents(polarCap(), cap, 7)
}

// Without normals the frame follows each face, as the primitive is shaded flat: every corner
// whose faces do not lie in one plane splits.
#test
{
    var strip = mirrorStrip()
    strip.normals.clear()
    requireTangents(strip, MirrorTangents, 8)

    var cap = polarCap()
    cap.normals.clear()
    let faces: [6] Vector4 = [
        {0.928477, -0.371391, 0, 1}, {0.981089, -0.18818, -0.045296, 1}, {0.974246, 0.222762, -0.034957, 1},
        {0.915212, 0.40282, 0.011112, 1}, {0.970624, 0.240089, -0.015688, 1}, {0.928477, -0.371391, 0, 1}]
    var expected: Array!{Vector4}
    for face in faces
    {
        for 3
        {
            expected.add(face)
        }
    }

    requireTangents(cap, expected.toSlice(), 18)
}

// Corners are welded by value whatever their indices: vertex 4 repeats vertex 1. A degenerate
// face takes the tangents of the good corners of its welded vertices, and a frame along X where
// it has none.
#test
{
    let positions: [7] Vector3  = [{0, 0, 0}, {1, 0, 0.2}, {0, 1, 0}, {1, 1, 0.3}, {1, 0, 0.2}, {2, 0.5, 0}, {1, 0, 0.2}]
    let normals:   [7] Vector3  = [{0, 0, 1}, {0.1, 0, 0.995}, {0, 0, 1}, {0.2, 0, 0.98}, {0.1, 0, 0.995}, {0, 0, 1}, {0, 0, 1}]
    let texCoords: [7] Vector2  = [{0, 1}, {0.5, 1}, {0, 0.3}, {0.6, 0.2}, {0.5, 1}, {1, 0.6}, {0.7, 0.9}]
    let indices:   [12] u32     = [0, 1, 2, 2, 4, 3, 4, 5, 3, 1, 6, 5]
    let expected:  [12] Vector4 = [
        {1, 0, 0, 1}, {0.994323, -0.036523, -0.099936, 1}, {0.998068, -0.062137, 0, 1},
        {0.998068, -0.062137, 0, 1}, {0.994323, -0.036523, -0.099936, 1}, {0.97668, -0.079497, -0.19944, 1},
        {0.994323, -0.036523, -0.099936, 1}, {1, 0, 0, 1}, {0.97668, -0.079497, -0.19944, 1},
        {0.994323, -0.036523, -0.099936, 1}, {1, 0, 0, 1}, {1, 0, 0, 1}]
    requireTangents(meshPrimitive(positions, normals, texCoords, indices), expected, 7)
}

// A split vertex repeats every attribute, deformations included.
#test
{
    var strip = mirrorStrip()
    for vertex in strip.positions.count
    {
        strip.colors.add({cast(f32, vertex), 0, 0, 1})
    }

    var target: MorphTarget
    for vertex in strip.positions.count
    {
        target.positions.add({0, 0, cast(f32, vertex)})
    }

    strip.targets.add(#move target)
    var influences: SkinInfluences
    for vertex in strip.positions.count
    {
        let joints: [4] u16 = [cast(u16, vertex), 0, 0, 0]
        influences.joints.add(joints)
        influences.weights.add({1, 0, 0, 0})
    }

    strip.influences.add(#move influences)
    let source = strip
    Swag.require(strip.generateTangents())
    Swag.require(strip.positions.count == 8)
    for corner in strip.indices.count
    {
        let vertex = strip.indices[corner]
        let origin = cast(f32, source.indices[corner])
        Swag.require(strip.colors[vertex].x == origin)
        Swag.require(strip.targets[0].positions[vertex].z == origin)
        Swag.require(cast(f32, strip.influences[0].joints[vertex * 4]) == origin)
        Swag.require(strip.influences[0].weights.count == 8)
    }

    // Without one coordinate per vertex, nothing changes.
    var bare = mirrorStrip()
    bare.texCoordSets.clear()
    Swag.require(not bare.generateTangents())
    Swag.require(bare.tangents.isEmpty() and bare.positions.count == 6)
}

// A scene generates tangents only for the primitives whose material reads a tangent frame, from
// the coordinates of its normal texture.
#test
{
    var scene:        Scene
    var normalMapped: Material
    normalMapped.setTexture(.Normal, {texture: 0, texCoord: 1})
    var unlit = normalMapped
    unlit.unlit = true
    var anisotropic: Material
    anisotropic.anisotropy.strength = 0.5
    scene.materials.add(normalMapped)
    scene.materials.add(unlit)
    scene.materials.add(anisotropic)
    scene.materials.add(Material{})

    // Set 1 mirrors set 0 in U, so the tangents tell which set was read.
    var mesh: Mesh
    for material in 5
    {
        var primitive = mirrorStrip()
        primitive.material = material < 4 ? cast(u32, material) : NoMaterial
        var mirrored: Array!{Vector2}
        for texCoord in primitive.texCoords()
        {
            mirrored.add({1 - texCoord.x, texCoord.y})
        }

        primitive.texCoordSets.add(#move mirrored)

        mesh.primitives.add(#move primitive)
    }

    // A variant can bring the frame the default material lacks.
    mesh.primitives[3].variants.add({0, 2})
    scene.meshes.add(#move mesh)
    scene.generateTangents()

    let primitives = ref scene.meshes[0].primitives
    Swag.require(primitives[0].tangents[primitives[0].indices[0]].isEqualEpsilon({-1, 0, 0, -1}, Tolerance))
    Swag.require(primitives[1].tangents.isEmpty())
    Swag.require(primitives[2].tangents[primitives[2].indices[0]].isEqualEpsilon({1, 0, 0, 1}, Tolerance))
    Swag.require(primitives[3].tangents.count == 8)
    Swag.require(primitives[4].tangents.isEmpty())
}
