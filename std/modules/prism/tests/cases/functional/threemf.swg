#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

func isNear(a, b: Vector3)->bool => (a - b).length() < 1e-6

// A build places a mesh several times, in millimeters and Z up. The scene holds the mesh once, in
// meters and Y up, with a facet normal on each corner.
#test
{
    let resources = Format.toString("<object id=\"4\" name=\"a &lt;b&gt; &#xE9;\">%</object>", TriangleMesh3mf)
    let build     = "<item objectid=\"4\"/><item objectid='4' transform=\"1 0 0 0 1 0 0 0 1 100 200 300\"/>"
    let model     = modelPart3mf("unit=\"millimeter\"", resources, build)
    Swag.require(Scene.canLoad("part.3MF"))
    for deflate in [false, true]
    {
        let scene = expect Scene.decode(package3mf(model, deflate).toSlice(), "part.3mf")
        Swag.require(scene.meshes.count == 1 and scene.nodes.count == 3 and scene.roots.count == 1)
        Swag.require(scene.nodes[1].mesh == 0 and scene.nodes[2].mesh == 0)
        Swag.require(scene.nodes[1].name == "a <b> é" and scene.triangleCount() == 2)
        Swag.require(scene.ignoredExtensions.isEmpty())

        let primitive = scene.meshes[0].primitives[0]
        Swag.require(primitive.positions.count == 3 and primitive.indices.count == 3)
        Swag.require(primitive.normals[2].z == 1 and primitive.material == NoMaterial)

        let transforms = scene.worldTransforms()
        Swag.require(isNear(transforms[1].transformPoint({0, 10, 0}), {0, 0, -0.01}))
        Swag.require(isNear(transforms[2].transformPoint({10, 0, 0}), {0.11, 0.3, -0.2}))
        Swag.require(isNear(transforms[2].transformNormal({0, 0, 1}).normalized(), {0, 1, 0}))
    }
}

// Every unit of the specification converts to meters, and millimeters are the default.
#test
{
    struct UnitCase
    {
        attribute: string
        size:      f32
    }

    let cases: [7] UnitCase = [{"", 0.01}, {"unit=\"micron\"", 0.00001}, {"unit=\"millimeter\"", 0.01}, {"unit=\"centimeter\"", 0.1},
                               {"unit=\"inch\"", 0.254}, {"unit=\"foot\"", 3.048}, {"unit=\"meter\"", 10}]
    let resources = Format.toString("<object id=\"1\">%</object>", TriangleMesh3mf)
    for unit in cases
    {
        let scene = expect load3mf(modelPart3mf(unit.attribute, resources, "<item objectid=\"1\"/>"))
        Swag.require(Math.abs(scene.bounds().max.x / unit.size - 1) < 1e-5)
    }

    requireError(try load3mf(modelPart3mf("unit=\"parsec\"", resources, "<item objectid=\"1\"/>")), Errors.InvalidFormatError)
}

// A facet of half a millimetre keeps its normal in metre units.
#test
{
    let resources = """<object id="1"><mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="0.0005" y="0" z="0"/><vertex x="0" y="0.0005" z="0"/></vertices><triangles><triangle v1="0" v2="1" v3="2"/></triangles></mesh></object>"""
    let scene     = expect load3mf(modelPart3mf("unit=\"meter\"", resources, "<item objectid=\"1\"/>"))
    let part      = ref scene.meshes[0].primitives[0]
    Swag.require(part.normals.count == 3)
    for normal in part.normals
    {
        Swag.require(Math.abs(normal.length() - 1) < 1e-4)
    }
}

// Components nest, apply their transform before the one that places them, and share their mesh.
// A mirrored placement keeps its negative determinant, by which renderers turn its faces.
#test
{
    let resources = Format.toString("""
        <object id="1">%</object>
        <object id="2"><components>
          <component objectid="1" transform="2 0 0 0 2 0 0 0 2 1 0 0"/>
          <component objectid="1" transform="-1 0 0 0 1 0 0 0 1 0 0 0"/>
        </components></object>
        <object id="3"><components><component objectid="2"/><component objectid="2"/></components></object>
        """, TriangleMesh3mf)
    let scene     = expect load3mf(modelPart3mf("unit=\"meter\"", resources, "<item objectid=\"3\" transform=\"0 1 0 -1 0 0 0 0 1 0 0 5\"/>"))
    Swag.require(scene.meshes.count == 1 and scene.nodes.count == 8 and scene.triangleCount() == 4)

    // Scaled by two and moved by one along X, then turned from X to Y and raised by five.
    let transforms = scene.worldTransforms()
    let scaled     = scene.nodes[2].children[0]
    let mirrored   = scene.nodes[2].children[1]
    Swag.require(isNear(transforms[scaled].transformPoint({10, 0, 0}), {0, 5, -21}))
    Swag.require(transforms[scaled].determinant() > 0 and transforms[mirrored].determinant() < 0)
}

// Objects of type `other` never print: they stay in the hierarchy, hidden. Supports are shown.
#test
{
    let resources = Format.toString("""
        <object id="1">%</object><object id="2" type="other">%</object><object id="3" type="support">%</object>
        <object id="4"><components><component objectid="1"/><component objectid="2"/><component objectid="3"/></components></object>
        """,
                                    TriangleMesh3mf,
                                    TriangleMesh3mf,
                                    TriangleMesh3mf)
    let scene = expect load3mf(modelPart3mf("", resources, "<item objectid=\"4\"/>"))
    Swag.require(scene.triangleCount() == 2 and scene.nodes.count == 5)
    Swag.require(scene.nodes[2].visible and not scene.nodes[3].visible and scene.nodes[4].visible)
}

// The production extension places the objects of other parts, each in its own unit.
#test
{
    let object = Format.toString("<object id=\"1\">%</object>", TriangleMesh3mf)
    let build  = "<item objectid=\"1\" p:path=\"/3D/Objects/a.model\" p:UUID=\"x\" transform=\"1 0 0 0 1 0 0 0 1 5 0 0\"/><item objectid=\"2\"/>"
    let root   = modelPart3mf("requiredextensions=\"p\"", "<object id=\"2\"><components><component objectid=\"1\" p:path=\"/3D/Objects/a.model\"/></components></object>", build)

    var package: TestPackage
    package.addPart("_rels/.rels", TestRelationships3mf)
    package.addPart("3D/main.model", root)
    package.addPart("3D/objects/A.model", modelPart3mf("unit=\"centimeter\"", object, "<item objectid=\"77\"/>"))
    let scene = expect Scene.decode(package.finish().toSlice(), "part.3mf")
    Swag.require(scene.meshes.count == 1 and scene.triangleCount() == 2)

    // Ten centimeters, after a move of five millimeters.
    Swag.require(isNear(scene.worldTransforms()[1].transformPoint({10, 0, 0}), {0.105, 0, 0}))
    Swag.require(isNear(scene.worldTransforms()[3].transformPoint({10, 0, 0}), {0.1, 0, 0}))

    // Only the root model can reach other parts.
    var nested: TestPackage
    let component = "<object id=\"1\"><components><component objectid=\"2\" p:path=\"/3D/main.model\"/></components></object>"
    nested.addPart("_rels/.rels", TestRelationships3mf)
    nested.addPart("3D/main.model", root)
    nested.addPart("3D/Objects/a.model", modelPart3mf("", component, ""))
    requireError(try Scene.decode(nested.finish().toSlice(), "part.3mf"), Errors.InvalidFormatError)
}

// A required extension the importer does not read fails the import and is named. An optional one
// is skipped and recorded, and so is an element whose prefix is not declared.
#test
{
    let resources = Format.toString("<object id=\"1\">%</object><b:lattice><object id=\"1\"/></b:lattice><v:x/>", TriangleMesh3mf)
    let item      = "<item objectid=\"1\"/>"
    let scene     = expect load3mf(modelPart3mf("xmlns:b=\"urn:beams\"", resources, item))
    Swag.require(scene.ignoredExtensions.count == 2)
    Swag.require(scene.ignoredExtensions[0] == "urn:beams" and scene.ignoredExtensions[1] == "v")

    var error: Swag.Error
    discard catch load3mf(modelPart3mf("xmlns:b=\"urn:beams\" requiredextensions=\"m p b\"", resources, item)) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)
    Swag.require(Utf8.indexOf(Errors.message(error.value()), "urn:beams") != Swag.U64.Max)

    discard catch load3mf(modelPart3mf("requiredextensions=\"q\"", resources, item)) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// A cancelled import stops with `ImportCancelledError`.
#test
{
    if not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var started: Swag.AtomicFlag
    var task:    Swag.Task!{bool}
    task.submit(func|ref started|()->bool
    {
        discard started.raise()
        while not Swag.isCancelled()
        {
            Threading.Thread.sleep(1_ms)
        }

        let resources = Format.toString("<object id=\"1\">%</object>", TriangleMesh3mf)
        var error: Swag.Error
        discard catch load3mf(modelPart3mf("", resources, "<item objectid=\"1\"/>")) into error
        return error.value() is ImportCancelledError
    })

    Threading.waitUntil("the cancellation worker starts", func|ref started|()->bool => started.isRaised())
    task.cancel()
    Swag.require(expect task.take())
}
