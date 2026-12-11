#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Returns a primitive of one triangle of material `material`.
func tracedTriangle(material: u32)->Primitive
{
    var result: #returntype
    let corners: [3] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}]
    let indices: [3] u32     = [0, 1, 2]
    result.positions.add(corners)
    result.indices.add(indices)
    result.material = material
    return result
}

// Two meshes: the first of an opaque and a glass primitive, the second of a masked one; a node
// places each, the second mirrored, and a third node places the first mesh again.
func tracedScene()->Scene
{
    var result: #returntype
    var first: Mesh
    first.primitives.add(tracedTriangle(0))
    first.primitives.add(tracedTriangle(1))
    var second: Mesh
    second.primitives.add(tracedTriangle(2))
    result.meshes.add(#move first)
    result.meshes.add(#move second)
    result.nodes.add(Node{mesh: 0, translation: {1, 0, 0}})
    result.nodes.add(Node{mesh: 1, scale: {-1, 1, 1}})
    result.nodes.add(Node{mesh: 0, translation: {0, 0, 5}})
    result.roots.add(0)
    result.roots.add(1)
    result.roots.add(2)
    return result
}

// The top level holds one instance per traced primitive of each live instance, in slot order,
// with its transform, winding and record; glass is left out, and removed instances are gone.
#test
{
    let scene = tracedScene()
    var world: RenderWorld
    world.extract(scene)

    var traced: RayTracingScene
    traced.primitives.add(RayPrimitive{traced: true, opaque: true, material: 0, vertices: {.Buffer, 10}, indices: {.Buffer, 11}})
    traced.primitives.add(RayPrimitive{traced: false, material: 1})
    traced.primitives.add(RayPrimitive{traced: true, opaque: false, material: 2, vertices: {.Buffer, 12}, indices: {.Buffer, 13}})
    traced.gather(ref world)

    Swag.require(traced.instances.count == 3 and traced.records.count == 3)
    Swag.require(traced.instances[0].primitive == 0 and traced.instances[1].primitive == 2 and traced.instances[2].primitive == 0)
    Swag.require(not traced.instances[0].mirrored and traced.instances[1].mirrored)
    requireVector(traced.instances[2].transform.transformPoint({}), {0, 0, 5})
    Swag.require(traced.records[1].vertices == 12 and traced.records[1].indices == 13 and traced.records[1].material == 2)
    Swag.require(traced.recordBytes().count == 3 * 32)

    world.remove(world.instanceOf(0))
    traced.gather(ref world)
    Swag.require(traced.instances.count == 2 and traced.instances[0].primitive == 2)
}

// The simplified material of hit shading keeps what a diffuse bounce sees.
#test
{
    var material = Material{baseColor: {0.5, 0.25, 1, 0.75}, metallic: 0.2, roughness: 0.7, emissive: {1, 0.5, 0}, emissiveStrength: 4}
    material.alphaMode   = .Mask
    material.alphaCutoff = 0.4
    material.doubleSided = true
    let record = RayMaterialRecord.from(material, 3, 4, 5, 6)
    Swag.require(record.baseColor == Vector4{0.5, 0.25, 1, 0.75})
    requireVector(record.emissive, {4, 2, 0})
    Swag.require(record.alphaCutoff == 0.4 and record.metallic == 0.2 and record.roughness == 0.7)
    Swag.require(record.baseColorTexture == 3 and record.baseColorSampler == 4 and record.emissiveTexture == 5 and record.emissiveSampler == 6)
    Swag.require(record.flags == RayMaterialRecord.Masked | RayMaterialRecord.DoubleSided)

    let opaque = RayMaterialRecord.from(Material{unlit: true}, 0, 0, 0, 0)
    Swag.require(opaque.alphaCutoff == 0 and opaque.flags == RayMaterialRecord.Unlit)
}
