#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

struct BinaryMayaFixture
{
    bytes: Array!{u8}
    wide:  bool
}

impl BinaryMayaFixture
{
    mtd word!{T}(value: T)
    {
        let start = .bytes.count
        .bytes.resize(start + #sizeof(T))
        Math.writeBigEndian!{T}(.bytes.toSlice(), start, value)
    }

    mtd chunk(tag: string, payload: [..] const u8, form: string = "")
    {
        let length = payload.count + form.count
        .bytes.add(tag)
        if .wide
        {
            .word(0x4F7F_0000_u32)
            .word(length)
        }
        else
        {
            .word(cast(u32, length))
        }

        .bytes.add(form)
        .bytes.add(payload)
        let alignment = .wide and form.count == 0 ? 8_u64 : 4_u64
        .bytes.resize(.bytes.count + (alignment - length % alignment) % alignment)
    }

    mtd container(kind: string, children: [..] const u8)
    {
        .chunk(.wide ? "FOR8" : "FOR4", children, form: kind)
    }

    mtd vector(name: string, x, y, z: f64)
    {
        var attribute: BinaryMayaFixture
        attribute.bytes.add(name)
        attribute.bytes.add([0_u8, 0x20])
        for value in [x, y, z]
        {
            attribute.word(cast #bit(u64, value))
        }

        .chunk("DBL3", attribute.bytes.toSlice())
    }

    mtd scalar(name: string, value: f64)
    {
        var attribute: BinaryMayaFixture
        attribute.bytes.add(name)
        attribute.bytes.add([0_u8, 0x24])
        attribute.word(cast #bit(u64, value))
        .chunk("DBLE", attribute.bytes.toSlice())
    }

    func cylinder(wide: bool, uvMode: f64)->BinaryMayaFixture
    {
        var transform = BinaryMayaFixture{wide: wide}
        transform.chunk("CREA", "\x0CRoot\0")

        var mesh = BinaryMayaFixture{wide: wide}
        mesh.chunk("CREA", "\x04CylinderShape\0Root\0")

        var source = BinaryMayaFixture{wide: wide}
        source.chunk("CREA", "\x08Constructor\0")
        source.scalar("r", 200)
        source.scalar("h", 400)
        source.scalar("sa", 4)
        source.scalar("sh", 2)
        source.scalar("sc", 1)
        source.scalar("cuv", uvMode)

        var link = BinaryMayaFixture{wide: wide}
        link.chunk("CWFL", "\0Constructor.out\0CylinderShape.i\0")
        var connections = BinaryMayaFixture{wide: wide}
        connections.container("CONN", link.bytes.toSlice())

        var scene = BinaryMayaFixture{wide: wide}
        scene.container("XFRM", transform.bytes.toSlice())
        scene.container("DMSH", mesh.bytes.toSlice())
        scene.container("PCYL", source.bytes.toSlice())
        scene.chunk(wide ? "LIS8" : "LIS4", connections.bytes.toSlice(), form: "CONS")

        var file = BinaryMayaFixture{wide: wide}
        file.container("Maya", scene.bytes.toSlice())
        return file
    }

    func quad(wide: bool, lastEdge = 0xE000_0003_u32, styled = false, offset = false, extras = false, instanced = false, referencing = false)->BinaryMayaFixture
    {
        var transform = BinaryMayaFixture{wide: wide}
        transform.chunk("CREA", "\x0CRoot\0")
        transform.vector("t", 100, 25, 0)
        transform.vector("r", 0, 0, Math.ConstF64.Pi / 2)

        if offset
        {
            var matrix: BinaryMayaFixture
            matrix.bytes.add("opm\0 ")
            for value in [1_f64, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 300, 1]
            {
                matrix.word(cast #bit(u64, value))
            }

            transform.chunk("MATR", matrix.bytes.toSlice())
        }

        var mesh = BinaryMayaFixture{wide: wide}
        var creation: Array!{u8}
        creation.add(0x84)
        creation.add("Quad\0Root\0")
        creation.add(0x80)
        creation.resize(creation.count + 15)
        mesh.chunk("CREA", creation.toSlice())
        mesh.chunk("FLGS", "v\0 ")
        var value: BinaryMayaFixture
        value.bytes.add("o\0 ")
        value.word(12_u32)
        for coordinate in [0_f32, 0, 0, 100, 0, 0, 100, 100, 0, 0, 100, 0]
        {
            value.word(cast #bit(u32, coordinate))
        }

        let edges: [8] u32 = [0x8000_0000, 1, 0x8000_0001, 2,
                              0x8000_0002, 3, 0x8000_0000, 3]
        value.word(cast(u32, edges.count) + (styled ? 2 : 0))
        for endpoint in edges
        {
            value.word(endpoint)
        }

        if styled
        {
            value.word(2_u32)
            value.word(0_u32)
            const TriangleEdges = [0_u32, 1, 0x6000_0004, 0x8000_0004, 2, 0xE000_0003]
            value.word(cast(u32, TriangleEdges.count))
            for edge in TriangleEdges
            {
                value.word(edge)
            }
        }
        else
        {
            let edgeLoop = [0_u32, 1, 2, lastEdge]
            value.word(cast(u32, edgeLoop.count))
            for edge in edgeLoop
            {
                value.word(edge)
            }
        }

        if wide
        {
            // Modern files can put a normal array before the UV sets.
            value.word(3_u32)
            for _ in 3
            {
                value.word(cast #bit(u32, 1e20_f32))
            }
        }

        if extras
        {
            // One locked normal and its index table.
            value.word(3_u32)
            for component in [0_f32, 1, 0]
            {
                value.word(cast #bit(u32, component))
            }
        }

        value.word(0_u32)
        value.word(extras ? 2_u32 : 1_u32)
        value.word(0_u32)
        value.bytes.add("map1\0")
        value.word(8_u32)
        for coordinate in [0_f32, 0, 1, 0, 1, 1, 0, 1]
        {
            value.word(cast #bit(u32, coordinate))
        }

        if styled
        {
            value.word(6_u32)
            for index in [0_u32, 1, 2, 0, 2, 3]
            {
                value.word(index)
            }

            var components: BinaryMayaFixture
            components.bytes.add("iog.og[7].gcl\0 ")
            components.word(1_u32)
            components.bytes.add("CMDF")
            components.word(1_u32)
            components.word(0_u32)
            components.word(0_u32)
            mesh.chunk("CMP#", components.bytes.toSlice())
        }
        else
        {
            value.word(4_u32)
            for index in 4
            {
                value.word(cast(u32, index))
            }
        }

        if extras
        {
            value.bytes.add("light\0")
            value.word(8_u32)
            for coordinate in [0_f32, 0, 0.5, 0, 0.5, 0.5, 0, 0.5]
            {
                value.word(cast #bit(u32, coordinate))
            }

            value.word(4_u32)
            for index in 4
            {
                value.word(cast(u32, index))
            }
        }

        mesh.chunk("MESH", value.bytes.toSlice())

        var file = BinaryMayaFixture{wide: wide}
        file.container("XFRM", transform.bytes.toSlice())
        file.container("DMSH", mesh.bytes.toSlice())
        if styled
        {
            var camera = BinaryMayaFixture{wide: wide}
            camera.chunk("CREA", "\x04Lens\0Root\0")
            file.container("DCAM", camera.bytes.toSlice())

            var shader = BinaryMayaFixture{wide: wide}
            shader.chunk("CREA", "\x08Paint\0")
            shader.vector("c", 1, 0.25, 0)
            file.container("RLAM", shader.bytes.toSlice())

            var group = BinaryMayaFixture{wide: wide}
            group.chunk("CREA", "\x08PaintGroup\0")
            file.container("SHAD", group.bytes.toSlice())

            var connections = BinaryMayaFixture{wide: wide}
            var assignment  = BinaryMayaFixture{wide: wide}
            assignment.chunk("CWFL", "\0Paint.oc\0PaintGroup.ss\0")
            connections.container("CONN", assignment.bytes.toSlice())
            assignment.bytes.clear()
            assignment.chunk("CWFL", "\0Quad.iog.og[7]\0PaintGroup.dsm[0]\0")
            connections.container("CONN", assignment.bytes.toSlice())
            file.chunk(wide ? "LIS8" : "LIS4", connections.bytes.toSlice(), form: "CONS")
        }

        if instanced
        {
            // The shading link of a second instance, without the record of its extra parent.
            var connections = BinaryMayaFixture{wide: wide}
            var link        = BinaryMayaFixture{wide: wide}
            link.chunk("CWFL", "\0Quad.iog[1]\0:initialShadingGroup.dsm[0]\0")
            connections.container("CONN", link.bytes.toSlice())
            file.chunk(wide ? "LIS8" : "LIS4", connections.bytes.toSlice(), form: "CONS")
        }

        if referencing
        {
            var header = BinaryMayaFixture{wide: wide}
            header.chunk("FREF", "asset.mb\0")
            file.container("HEAD", header.bytes.toSlice())
        }

        var result = BinaryMayaFixture{wide: wide}
        result.container("Maya", file.bytes.toSlice())
        return result
    }
}

#test
{
    Swag.require(Scene.canLoad("shape.MB"))
    for wide in [false, true]
    {
        let fixture = BinaryMayaFixture.quad(wide)
        let scene   = expect Scene.decode(fixture.bytes.toSlice(), "")
        requireCounts(scene, 2, 1, 0, 0, 2)
        Swag.require(scene.nodes[0].name == "Root" and scene.nodes[1].name == "Quad")
        Swag.require(scene.nodes[0].children.toSlice() == [1_u32])
        let world = scene.worldTransforms()
        Swag.require(world[1].transformPoint({1, 0, 0}).isEqualEpsilon({1, 1.25, 0}, 1e-5))

        let part = ref scene.meshes[0].primitives[0]
        Swag.require(part.positions[2] == Vector3{1, 1, 0})
        Swag.require(part.texCoords()[0] == Vector2{0, 1} and part.texCoords()[2] == Vector2{1, 0})
        Swag.require(part.normals[2] == Vector3.UnitZ)
    }
}

#test
{
    let valid = BinaryMayaFixture.quad(true)
    let bytes = valid.bytes.toSlice()
    requireError(try Scene.decode(bytes[until bytes.count - 1], "quad.mb"), Errors.InvalidFormatError)
    requireError(try Scene.decode(bytes, "quad.mb", options: {maxNodes: 1}), Errors.OverflowError)
    requireError(try Scene.decode(bytes, "quad.mb", options: {maxVertices: 3}), Errors.OverflowError)
    requireError(try Scene.decode(bytes, "quad.mb", options: {maxIndices: 5}), Errors.OverflowError)

    let badEdge = BinaryMayaFixture.quad(false, 0xE000_0010)
    requireError(try Scene.decode(badEdge.bytes.toSlice(), ""), Errors.InvalidFormatError)
    let missingEnd = BinaryMayaFixture.quad(false, 0x8000_0003)
    requireError(try Scene.decode(missingEnd.bytes.toSlice(), ""), Errors.InvalidFormatError)
}

#test
{
    let fixture = BinaryMayaFixture.quad(true, styled: true)
    let scene   = expect Scene.decode(fixture.bytes.toSlice(), "quad.mb")
    requireCounts(scene, 3, 1, 1, 0, 2)
    Swag.require(scene.cameras.count == 1 and scene.cameras[0].name == "Lens")
    let parts = ref scene.meshes[0].primitives
    Swag.require(parts.count == 2 and parts[1].material == NoMaterial)
    let material = ref scene.materials[parts[0].material]
    Swag.require(material.name == "Paint" and material.roughness == 1)
    Swag.require(material.baseColor == Vector4{0.8, 0.2, 0, 1})
}

#test
{
    for wide in [false, true]
    {
        let fixture = BinaryMayaFixture.cylinder(wide, 3)
        let bytes   = fixture.bytes.toSlice()
        let scene   = expect Scene.decode(bytes, "", options: {maxVertices: 56, maxIndices: 72})
        requireCounts(scene, 2, 1, 0, 0, 24)

        let part   = ref scene.meshes[0].primitives[0]
        let bounds = part.bounds()
        Swag.require(part.positions.count == 56 and part.texCoords().count == 56)
        Swag.require(bounds.min.isEqualEpsilon({-2, -2, -2}, 1e-5))
        Swag.require(bounds.max.isEqualEpsilon({2, 2, 2}, 1e-5))
        Swag.require(part.positions[0].isEqualEpsilon({0, -2, -2}, 1e-5))
        Swag.require(part.normals[0].isEqualEpsilon(-Vector3.UnitZ, 1e-5))
        Swag.require(part.normals[32] == -Vector3.UnitY and part.normals[44] == Vector3.UnitY)
        Swag.require(part.texCoords()[0] == Vector2{0.375, 0.6875})
        Swag.require(part.texCoords()[13] == Vector2{0.625, 0.6875})

        requireError(try Scene.decode(bytes, "cylinder.mb", options: {maxVertices: 55}), Errors.OverflowError)
        requireError(try Scene.decode(bytes, "cylinder.mb", options: {maxIndices: 71}), Errors.OverflowError)
    }

    let fixture = BinaryMayaFixture.cylinder(true, 0)
    let scene   = expect Scene.decode(fixture.bytes.toSlice(), "cylinder.mb")
    Swag.require(scene.meshes[0].primitives[0].texCoords().count == 0)
}

// A binary matrix attribute carries the offset parent matrix as sixteen doubles.
#test
{
    for wide in [false, true]
    {
        let fixture = BinaryMayaFixture.quad(wide, offset: true)
        let scene   = expect Scene.decode(fixture.bytes.toSlice(), "quad.mb")
        let world   = scene.worldTransforms()
        Swag.require(world[1].transformPoint({1, 0, 0}).isEqualEpsilon({1, 1.25, 3}, 1e-5))
    }
}

// Both UV sets are read, and a locked normal the import cannot place is named.
#test
{
    // The wide fixture already holds a table of unlocked normals.
    scope
    {
        let fixture = BinaryMayaFixture.quad(false, extras: true)
        let scene   = expect Scene.decode(fixture.bytes.toSlice(), "quad.mb")
        let part    = ref scene.meshes[0].primitives[0]
        Swag.require(part.texCoordSets.count == 2)
        Swag.require(part.texCoords()[2] == Vector2{1, 0} and part.texCoords(1)[2] == Vector2{0.5, 0.5})
        Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "Maya Binary locked normals")
    }
}

// The extra parents of a binary instance are not decoded, so the placement left out is named.
#test
{
    for wide in [false, true]
    {
        let fixture = BinaryMayaFixture.quad(wide, instanced: true)
        let scene   = expect Scene.decode(fixture.bytes.toSlice(), "quad.mb")
        Swag.require(scene.ignoredExtensions.count == 1)
        Swag.require(scene.ignoredExtensions[0] == "Maya instance placements of Quad without saved parent links")
    }
}

// Binary file references are not decoded, and their presence is named.
#test
{
    for wide in [false, true]
    {
        let fixture = BinaryMayaFixture.quad(wide, referencing: true)
        let scene   = expect Scene.decode(fixture.bytes.toSlice(), "quad.mb")
        Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "Maya Binary file references")
    }
}
