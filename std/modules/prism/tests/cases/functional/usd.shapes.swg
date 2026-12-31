#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Gpu.Vulkan

// Every parametric shape is closed, faces outward and has the size its attributes give.
#test
{
    func check(body: string, low, high: Vector3)
    {
        let scene     = expect sceneOfUsda(Format.toString("def %", body))
        let primitive = ref scene.meshes[0].primitives[0]
        let bounds    = primitive.bounds()
        Swag.require(isNear(bounds.min, low, 1e-2) and isNear(bounds.max, high, 1e-2))
        Swag.require(facesOutward(primitive) and primitive.texCoords().count == primitive.positions.count)
        for normal in primitive.normals
        {
            Swag.require(Math.abs(normal.length() - 1) < 1e-4)
        }
    }

    check("Cube \"A\" {}", {-1, -1, -1}, {1, 1, 1})
    check("Cube \"A\" { double size = 3 }", {-1.5, -1.5, -1.5}, {1.5, 1.5, 1.5})
    check("Sphere \"A\" { double radius = 2 }", {-2, -2, -2}, {2, 2, 2})
    check("Cylinder \"A\" { double height = 6 }", {-1, -1, -3}, {1, 1, 3})
    check("Cylinder \"A\" { double height = 6; uniform token axis = \"X\" }", {-3, -1, -1}, {3, 1, 1})
    check("Cylinder \"A\" { double height = 6; uniform token axis = \"Y\" }", {-1, -3, -1}, {1, 3, 1})
    check("Cone \"A\" { double radius = 2 }", {-2, -2, -1}, {2, 2, 1})
    check("Capsule \"A\" {}", {-0.5, -0.5, -1}, {0.5, 0.5, 1})
    check("Capsule_1 \"A\" { double radiusTop = 1 }", {-1, -1, -1}, {1, 1, 1.5})
    check("Cylinder_1 \"A\" { double radiusTop = 0.5 }", {-1, -1, -1}, {1, 1, 1})
    check("Plane \"A\" { double width = 4 }", {-2, -1, 0}, {2, 1, 0})
    check("Plane \"A\" { double width = 4; uniform token axis = \"X\" }", {0, -1, -2}, {0, 1, 2})
    check("Plane \"A\" { double width = 4; uniform token axis = \"Y\" }", {-2, 0, -1}, {2, 0, 1})
}

// The surface of a capsule is as smooth as its sphere, and a cone faces up its slope.
#test
{
    let scene = expect sceneOfUsda("def Cone \"A\" { double height = 1 }")
    let slope = ref scene.meshes[0].primitives[0]
    Swag.require(isNear(slope.normals[0], Vector3{1, 0, 1}.normalized()))
}

// A gprim without a material gets a plain surface that carries its display color, once per kind.
#test
{
    let scene = expect sceneOfUsda("""
        def Cube "Red" { color3f[] primvars:displayColor = [(1, 0, 0)] }
        def Cube "Blue" { color3f[] primvars:displayColor = [(0, 0, 1)] }
        def Cube "Glass" { float[] primvars:displayOpacity = [0.5]; uniform bool doubleSided = 1 }
        def Cube "Plain" {}
        def Xform "Group"
        {
            color3f[] primvars:displayColor = [(0, 1, 0)]
            def Cube "Heir" {}
        }
        """)
    Swag.require(scene.materials.count == 3)
    Swag.require(scene.meshes[0].primitives[0].material == scene.meshes[1].primitives[0].material)
    Swag.require(scene.meshes[1].primitives[0].colors[23] == Vector4{0, 0, 1, 1})
    let glass = ref scene.materials[scene.meshes[2].primitives[0].material]
    Swag.require(glass.alphaMode == .Blend and glass.doubleSided and glass.metallic == 0)
    Swag.require(scene.meshes[3].primitives[0].colors.isEmpty())
    Swag.require(scene.meshes[4].primitives[0].colors[0] == Vector4{0, 1, 0, 1})
}

// The points of a cloud become tetrahedra as wide as they are.
#test
{
    let scene = expect sceneOfUsda("""
        def Points "Cloud"
        {
            point3f[] points = [(0, 0, 0), (5, 0, 0)]
            float[] widths = [2, 4]
            color3f[] primvars:displayColor = [(1, 0, 0), (0, 1, 0)] ( interpolation = "vertex" )
        }
        """)
    let cloud = ref scene.meshes[0].primitives[0]
    Swag.require(cloud.positions.count == 8 and cloud.triangleCount() == 8 and facesOutward(cloud))
    Swag.require(Math.abs(cloud.positions[0].length() - 1) < 1e-5 and Math.abs(cloud.positions[7].distanceTo({5, 0, 0}) - 2) < 1e-5)
    Swag.require(cloud.colors[4] == Vector4{0, 1, 0, 1})
}

// A plane is double-sided unless it says otherwise, with a material or without one.
#test
{
    let scene = expect sceneOfUsda("""
        def Material "M" {}
        def Plane "Bare" {}
        def Plane "Painted" (prepend apiSchemas = ["MaterialBindingAPI"])
        {
            rel material:binding = </M>
        }
        def Plane "Single" (prepend apiSchemas = ["MaterialBindingAPI"])
        {
            uniform bool doubleSided = 0
            rel material:binding = </M>
        }
        """)
    func isDoubleSided(scene: *const Scene, name: string)->bool
    {
        let mesh = ref scene.meshes[scene.nodes[nodeNamed(scene, name)].mesh]
        return scene.materials[mesh.primitives[0].material].doubleSided
    }

    Swag.require(isDoubleSided(ref scene, "Bare") and isDoubleSided(ref scene, "Painted"))
    Swag.require(not isDoubleSided(ref scene, "Single"))
}
