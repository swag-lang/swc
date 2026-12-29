#global private

using Core, Core.Math

// One corner as Blender evaluates it: position, corner normal, then the two UV maps.
struct HingeCorner
{
    position: Vector3
    normal:   Vector3
    paint:    Vector2
    atlas:    Vector2
}

const SharpHinge: [8] HingeCorner =
    [
        {{0, 0, 0}, {0, 0, 1}, {0, 1}, {0, 1}},
        {{0, 1, 0}, {0, 0, 1}, {0, 0}, {0, 0.5}},
        {{-1, 1, 0}, {0, 0, 1}, {0.5, 0}, {0.25, 0.5}},
        {{-1, 0, 0}, {0, 0, 1}, {0.5, 1}, {0.25, 1}},
        {{0, 0, 0}, {-0.447214, 0, 0.894427}, {0, 1}, {0.5, 1}},
        {{1, 0, 0.5}, {-0.447214, 0, 0.894427}, {0.5, 1}, {0.75, 1}},
        {{1, 1, 0.5}, {-0.447214, 0, 0.894427}, {0.5, 0}, {0.75, 0.5}},
        {{0, 1, 0}, {-0.447214, 0, 0.894427}, {0, 0}, {0.5, 0.5}}]
const CustomHinge: [8] HingeCorner =
    [
        {{0, 0, 0}, {-0.28731, 0, 0.957838}, {0, 1}, {0, 1}},
        {{0, 1, 0}, {-0.195838, 0.048947, 0.979414}, {0, 0}, {0, 0.5}},
        {{-1, 1, 0}, {-0.099001, 0.098986, 0.990152}, {0.5, 0}, {0.25, 0.5}},
        {{-1, 0, 0}, {0, 0, 1}, {0.5, 1}, {0.25, 1}},
        {{0, 0, 0}, {0.099403, 0.049668, 0.993807}, {0, 1}, {0.5, 1}},
        {{1, 0, 0.5}, {0.195228, 0.0976, 0.975889}, {0.5, 1}, {0.75, 1}},
        {{1, 1, 0.5}, {0.287414, -0.000033, 0.957807}, {0.5, 0}, {0.75, 0.5}},
        {{0, 1, 0}, {0.371033, 0.046339, 0.927463}, {0, 0}, {0.5, 0.5}}]

func requireHinge(part: *const Prism.Primitive, expected: [..] const HingeCorner)
{
    Swag.require(part.positions.count == 8 and part.triangleCount() == 4)
    Swag.require(part.texCoordSets.count == 2)
    let paint = part.texCoords(0)
    let atlas = part.texCoords(1)
    var seen: [8] bool
    for corner in expected
    {
        var found = false
        for position, vertex in part.positions
        {
            if seen[vertex] or
               not position.isEqualEpsilon(corner.position, 1e-5) or
               not paint[vertex].isEqualEpsilon(corner.paint, 1e-5) or
               not atlas[vertex].isEqualEpsilon(corner.atlas, 1e-5) or
               not part.normals[vertex].isEqualEpsilon(corner.normal, 2e-4)
            {
                continue
            }

            seen[vertex] = true
            found        = true
            break
        }

        Swag.require(found)
    }
}

// Blender 4.2 and 5.3 saved the same file: a hinge with a sharp fold and a shape key, a hinge
// with edited normals, and a smooth grid. The paint map mirrors across the hinge, the atlas map,
// which the material reads, splits there.
#test
{
    for name in ["hinge-4.2.blend", "hinge-5.3.blend"]
    {
        let model = expect Prism.Scene.load(testFixturePath(name))
        var checked = 0
        for ref node in model.nodes where node.mesh != Prism.NoMesh
        {
            let part = ref model.meshes[node.mesh].primitives[0]
            if node.name == "Grid"
            {
                // Every source vertex of the continuous grid is emitted once.
                Swag.require(part.positions.count == 81 and part.triangleCount() == 128)
                checked += 1
                continue
            }

            Swag.require(model.materials[part.material].texture(.BaseColor).texCoord == 1)
            if node.name == "Sharp"
            {
                requireHinge(part, SharpHinge)
                // The shape key lifts source vertex `i` by a tenth of `i`; welded corners
                // keep their source vertex.
                Swag.require(part.targets.count == 1)
                for position, vertex in part.positions
                {
                    let source = position.x < -0.5 ? (position.y > 0.5 ? 2 : 3)
                                 : position.x > 0.5 ? (position.y > 0.5 ? 5 : 4)
                                 : position.y > 0.5 ? 1 : 0
                    let lift = part.targets[0].positions[vertex]
                    Swag.require(Math.abs(lift.z - cast(f32, source) * 0.1) < 1e-5)
                }

                checked += 1
            }
            else if node.name == "Custom"
            {
                requireHinge(part, CustomHinge)
                checked += 1
            }
        }

        Swag.require(checked == 3)
    }
}

// Blender before 4.1 ignores sharp edges without Auto Smooth, and with it also splits edges
// beyond the Auto Smooth angle. The 4.2 layout is relabeled as 4.0 to reach both rules.
#test
{
    let file = expect File.readAllBytes(testFixturePath("hinge-4.2.blend"))
    let raw  = expect Compress.Zstd.decompress(file.toSlice(), 4 * 1024 * 1024)

    func relabeled(raw: [..] const u8, autoSmooth: bool)->Prism.Scene
    {
        var bytes: Array!{u8}
        bytes.add(raw)
        Swag.require(bytes[9] == '4' and bytes[10] == '0' and bytes[11] == '2')
        bytes[11] = '0'

        var document = Prism.Blender.Document{reader: {bytes: bytes.toSlice()}}
        expect document.read()
        for ref block in document.blocks where block.structure < document.schema.structures.count
        {
            if document.schema.structures[block.structure].name != "Mesh"
            {
                continue
            }

            let mesh  = expect document.record(deref block, "Mesh")
            let flag  = expect document.fieldOffset(mesh, expect document.field(mesh, "flag"), 2)
            let angle = expect document.fieldOffset(mesh, expect document.field(mesh, "smoothresh"), 4)
            bytes[flag]  = autoSmooth ? bytes[flag] | 0x20 : bytes[flag] & 0xDF
            Math.writeLittleEndian!{u32}(bytes.toSlice(), angle, cast #bit(u32, 0.001_f32))
        }

        return expect Prism.Scene.decode(bytes.toSlice(), "relabeled.blend")
    }

    func positionsOf(scene: *const Prism.Scene, name: string)->u64
    {
        for ref node in scene.nodes where node.mesh != Prism.NoMesh and node.name == name
        {
            return scene.meshes[node.mesh].primitives[0].positions.count
        }

        Swag.require(false, name)
        return 0
    }

    let plain = relabeled(raw.toSlice(), false)
    Swag.require(positionsOf(ref plain, "Grid") == 81)
    for ref node in plain.nodes where node.mesh != Prism.NoMesh and node.name == "Sharp"
    {
        // The marked fold is smooth again, so both faces share the normal of each fold point.
        let part = ref plain.meshes[node.mesh].primitives[0]
        for position, vertex in part.positions where Math.abs(position.x) < 1e-5
        {
            Swag.require(Math.abs(part.normals[vertex].x + 0.22975) < 1e-3)
        }
    }

    let angled = relabeled(raw.toSlice(), true)
    Swag.require(positionsOf(ref angled, "Grid") > 81)
    Swag.require(positionsOf(ref angled, "Sharp") == 8)
}
