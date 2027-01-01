#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Math, Core.Errors

struct DecalSource
{
    material:    s32
    materialSet: bool
    size:        Vector3 = {1.28, 2.56, 2.56}
    order:       s32
    facing:      f32     // As [[Prism.Decal.facing]].
}

private struct PlacedDecal
{
    node, material: u32
    order: s32
    size:  Vector3
    facing: f32
}

private struct PlacedWater
{
    node:           u32
    local:          Prism.Bounds
    ocean:          bool
    requireAligned: bool
}

struct MapSurfaces
{
    decals: Array!{PlacedDecal}
    water:  Array!{PlacedWater}
}

impl MapSurfaces
{
    mtd addDecal(node, material: u32, source: DecalSource)
        where ends .decals
    {
        .decals.add({node, material, source.order, source.size, source.facing})
    }

    mtd addWater(node: u32, local: Prism.Bounds, ocean: bool, requireAligned = false)
        where ends .water
    {
        .water.add({node, local, ocean, requireAligned})
    }

    mtd finish(scene: *Prism.Scene)
        where ends scene.waterSurfaces
        where ends scene.decals
    {
        if .decals.isEmpty() and .water.isEmpty()
        {
            return
        }

        let transforms = scene.worldTransforms()
        .decals.sort(func(a, b) => a.order != b.order ? a.order <=> b.order : a.node <=> b.node)
        for ref decal in .decals where scene.nodes[decal.node].visible
        {
            // Unreal maps U to the decal's Z axis and V to its Y axis, which the conversion of the axes exchanges.
            let axes = Matrix4x4{m: [[decal.size.x, 0, 0, 0], [0, 0, decal.size.z, 0], [0, decal.size.y, 0, 0], [0, 0, 0, 1]]}
            let box  = axes.multiplied(transforms[decal.node])
            if Math.abs(box.determinant()) > 1e-12
            {
                scene.decals.add({boxToWorld: box, material: decal.material, facing: decal.facing, coversRelief: true})
            }
        }

        for ref water in .water where scene.nodes[water.node].visible
        {
            let world = transforms[water.node]
            let point = world.transformPoint(Vector3.Zero)
            if water.ocean
            {
                scene.waterSurfaces.add({geometry: .Ocean, elevation: point.y})
                continue
            }

            if water.requireAligned and not isAlignedWaterPlane(world)
            {
                continue
            }

            let bounds = water.local.transformed(world)
            let size   = bounds.size()
            if size.x <= 0.02 or size.z <= 0.02 or size.y > 0.03
            {
                // The native water pass draws a horizontal rectangle. Keep non-horizontal
                // geometry on its original mesh path.
                continue
            }

            let pivot = bounds.center()
            let span  = Math.min(size.x, size.z)
            scene.waterSurfaces.add({center: {pivot.x, pivot.z}, halfSize: {size.x * 0.5, size.z * 0.5}, elevation: pivot.y,
                                     wavelength: Math.clamp(span * 0.5, 0.25, 14), waveHeight: Math.min(span * 0.012, 0.09), foam: 0.35})
            scene.nodes[water.node].mesh = Prism.NoMesh
        }
    }
}

// The bounded Prism surface uses the world X/Z axes. Keep other placed planes as meshes.
private func isAlignedWaterPlane(world: Matrix4x4)->bool
{
    let x = world.transformDirection({1, 0, 0}).normalized()
    let z = world.transformDirection({0, 0, 1}).normalized()
    return (Math.abs(x.x) > 0.99999 and Math.abs(z.z) > 0.99999) or
           (Math.abs(x.z) > 0.99999 and Math.abs(z.x) > 0.99999)
}

func readDecal(package: *const Package, object: ObjectExport, result: *DecalSource) fail
{
    var reader = try package.objectData(object)
    try package.beginObjectProperties(ref reader)
    var property: Property
    while try package.readProperty(ref reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "DecalMaterial":
            result.material    = try field.number!{s32}()
            result.materialSet = true

        case "DecalSize":
            let size = try readVector(ref field)
            result.size = {size.x * 0.01, size.z * 0.01, size.y * 0.01}

        case "SortOrder":
            result.order = try field.number!{s32}()

        default:
            break
        }
    }
}

func blueprintPath(package: *const Package, object: ObjectExport)->String
{
    if object.outer > 0 and cast(u64, object.outer) <= package.exports.count
    {
        let owner = package.exports[cast(u64, object.outer - 1)]
        let kind  = package.className(owner)
        if Utf8.endsWith(kind, "_C")
        {
            return package.importPath(owner.classIndex)
        }
    }

    return {}
}

func blueprintComponent(package: *const Package, name: string, kind: string)->s32
{
    let generated = Format.toString("%_GEN_VARIABLE", name)
    for object, index in package.exports where package.className(object) == kind
    {
        let candidate = package.name(object.nameIndex)
        if candidate == generated or candidate == name
        {
            return cast(s32, index)
        }
    }

    return -1
}

func isWaterPlane(package: *const Package, object: ObjectExport)->bool
{
    // These are static plane components used by water Blueprints. An ordinary mesh
    // named for water by itself is not a reliable signal of a water surface.
    let name = package.name(object.nameIndex)
    if name != "WaterPlane" and name != "WaterMesh" and name != "WaterSurface"
    {
        return false
    }

    let owner = String.toLower(blueprintPath(package, object), .Unicode)
    return Utf8.contains(owner, "water") or Utf8.contains(owner, "ocean")
}

// Recognizes an ordinary placed plane with an authored translucent water material. A similarly
// named opaque river bed or a waterfall keeps its original mesh.
func usesWaterMaterial(scene: *const Prism.Scene, mesh: *const Prism.Mesh)->bool
{
    if Latin1.compare(mesh.name, "Plane", ignoreCase: true) or mesh.primitives.count != 1
    {
        return false
    }

    let primitive = ref mesh.primitives[0]
    if primitive.triangleCount() != 2 or primitive.material >= scene.materials.count
    {
        return false
    }

    let material = ref scene.materials[primitive.material]
    if material.alphaMode != .Blend
    {
        return false
    }

    let name = String.toLower(material.name, .Unicode)
    return name == "m_water" or name == "mi_water" or
           Utf8.startsWith(name, "m_water_") or Utf8.startsWith(name, "mi_water_")
}
