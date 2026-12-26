#global private

using Core, Core.Math, Core.Errors

// A flat and a tilted receiver, plus three faces that the layer should reject.
const Receivers: [5] Scatter.Triangle = [
    {{0, 0, 0}, {0, 0, 4}, {4, 0, 0}},
    {{8, 0, 0}, {8, 0, 4}, {12, 2, 0}},
    {{0, -2, 0}, {4, -2, 0}, {0, -2, 4}},
    {{20, 0, 0}, {20, 0, 4}, {24, 0, 0}, 0},
    {{28, 0, 0}, {28, 0, 0}, {28, 0, 0}}]

const Prototypes: [2] Scatter.Prototype = [
    {mesh: 0, weight: 1, minScale: 0.6, maxScale: 1.4, alignToNormal: true},
    {mesh: 1, weight: 3, minScale: 0.4, maxScale: 0.5}]

func sceneWithPrototypes()->Scene
{
    var result: #returntype
    result.meshes.add({})
    result.meshes.add({})
    return result
}

#test
{
    var scene = sceneWithPrototypes()
    let count = expect Scatter.place(ref scene, Receivers, Prototypes, {density: 500, maxInstances: 2_500, seed: 39})
    Swag.require(count == 2_500 and scene.nodes.count == 2 and scene.roots.count == 2)
    Swag.require(scene.meshes.count == 2 and scene.nodes[0].mesh == 0 and scene.nodes[1].mesh == 1)
    Swag.require(scene.nodes[0].instances.count > 550 and scene.nodes[0].instances.count < 700)
    Swag.require(scene.nodes[0].instances.count + scene.nodes[1].instances.count == count)

    var onFlat, onSlope: u32
    for node in scene.nodes
    {
        let prototype = ref Prototypes[node.mesh]
        for placement in node.instances
        {
            let p     = placement.position
            let start = p.x < 8 ? 0.0_f32 : 8.0_f32
            Swag.require(p.x >= start and p.z >= 0 and p.x - start + p.z <= 4.00001)
            Swag.require(Math.abs(p.y - (start == 0 ? 0 : (p.x - start) * 0.5)) < 0.00001)
            let normal     = start == 0 ? Vector3.UnitY : Vector3{-0.5, 1, 0}.normalized()
            let expectedUp = prototype.alignToNormal ? normal : Vector3.UnitY
            Swag.require((placement.rotation.rotate(Vector3.UnitY) - expectedUp).length() < 0.00001)
            Swag.require(placement.scale.x >= prototype.minScale and placement.scale.x <= prototype.maxScale)
            Swag.require(placement.scale.x == placement.scale.y and placement.scale.y == placement.scale.z)
            if start == 0
            {
                onFlat += 1
            }
            else
            {
                onSlope += 1
            }
        }
    }

    // Budgeting preserves the face's weighted area and does not truncate the later face.
    Swag.require(onFlat > 1_170 and onFlat < 1_190 and onFlat + onSlope == count)
}

#test
{
    var mesh:      Mesh
    var primitive: Primitive
    primitive.positions.add([Vector3{0, 0, 0}, {0, 0, 1}, {1, 0, 0}])
    primitive.indices.add([0_u32, 1, 2])
    mesh.primitives.add(#move primitive)
    let faces = expect Scatter.trianglesOf(ref mesh, Matrix4x4.createTRS({-10, 3, -20}, Quaternion.Identity, {2, 1, 3}))
    Swag.require(faces.count == 1 and faces[0].b == Vector3{-10, 3, -17})
    Swag.require(faces[0].c == Vector3{-8, 3, -20})

    var scene = sceneWithPrototypes()
    let prototypes: [1] Scatter.Prototype = [{mesh: 0, randomYaw: false}]
    Swag.require(expect Scatter.place(ref scene, faces.toSlice(), prototypes, {density: 10}) == 30)
    Swag.require(expect Scatter.place(ref scene, faces.toSlice(), prototypes, {maxInstances: 0}) == 0)
    Swag.require(expect Scatter.place(ref scene, [], prototypes) == 0)
    requireError(try Scatter.place(ref scene, faces.toSlice(), [Scatter.Prototype{mesh: 2}]), BadParameterError)
    requireError(try Scatter.place(ref scene, faces.toSlice(), prototypes, {minUpDot: 2}), BadParameterError)
    requireError(try Scatter.place(ref scene, [Scatter.Triangle{density: -1}], prototypes), BadParameterError)
    Swag.require(scene.nodes.count == 1 and scene.roots.count == 1 and scene.nodes[0].instances.count == 30)

    mesh.primitives[0].indices[2] = 3
    requireError(try Scatter.trianglesOf(ref mesh), BadParameterError)
}

// Both compiled kernels produce the same placements as the native sampler. Force small batches
// so one ends inside a face and another crosses a face boundary, with a partially used workgroup.
#test
{
    let options = Scatter.Options{density: 7, seed: 93}
    var native  = sceneWithPrototypes()
    let count   = expect Scatter.place(ref native, Receivers, Prototypes, options)
    Swag.require(count > 100)
    for language in [ShaderLanguage.Glsl, .Swag]
    {
        let device = expect openCpuTestDevice(language: language)
        defer closeCpuTestDevice(device)
        device.caps.maxStorageBufferBytes = 17 * #sizeof(Shading.U32x4)
        var scene = sceneWithPrototypes()
        let gpu:     IDevice = device
        var profile: Scatter.Profile
        Swag.require(expect Scatter.place(ref scene, Receivers, Prototypes, options, gpu, ref profile) == count)
        Swag.require(profile.dispatches > 1 and profile.dispatches == device.stats().dispatches)
        Swag.require(scene.nodes.count == native.nodes.count)
        for node, index in scene.nodes
        {
            let original = ref native.nodes[index]
            Swag.require(node.mesh == original.mesh and node.instances.count == original.instances.count)
            for placement, i in node.instances
            {
                let other = ref original.instances[i]
                Swag.require(placement.position == other.position and placement.scale == other.scale)
                Swag.require(placement.rotation.rotate(Vector3.UnitZ) == other.rotation.rotate(Vector3.UnitZ))
            }
        }
    }
}

#test
{
    var catalog    = sceneWithPrototypes()
    let options    = Scatter.Options{density: 9, seed: 63}
    let placements = expect Scatter.cellPlacements(ref catalog, Receivers, Prototypes, options)
    Swag.require(catalog.nodes.isEmpty() and catalog.roots.isEmpty())
    Swag.require(expect Scatter.place(ref catalog, Receivers, Prototypes, options) == placements.count)
    var first = 0_u64
    for node in catalog.nodes
    {
        for placement in node.instances
        {
            let cell = ref placements[first]
            Swag.require(cell.mesh == node.mesh and cell.transform.transformPoint(Vector3.Zero) == placement.position)
            first += 1
        }
    }
}
