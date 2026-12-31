#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Stages and documents that hold many entries side by side, which the importers find by name or by
// identifier: each lookup must still reach the right one.

// Meshes bind materials among many siblings, and an instance reaches one of them through the many
// children of its prototype.
#[Swag.TestTag("stress")]
#test
{
    const Count = 2000_u64

    var materials, meshes: String
    for index in Count
    {
        materials += Format.toString("""
            def Material "Paint%"
            {
                token outputs:surface.connect = </Looks/Paint%/Surface.outputs:surface>
                def Shader "Surface"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor = (%, 0, 0)
                    token outputs:surface
                }
            }

            """, index, index, cast(f32, index) / Count)
        meshes += Format.toString("""
            def Mesh "Triangle%"
            {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
                uniform token subdivisionScheme = "none"
                rel material:binding = </Looks/Paint%>
            }

            """, index, Count - 1 - index)
    }

    let scene = expect sceneOfUsda(Format.toString("""
        def Scope "Looks"
        {
        %
        }

        class Xform "Kit"
        {
        %
        }

        def Xform "Copy" (
            instanceable = true
            references = </Kit>
        )
        {
        }
        """, materials, meshes))

    Swag.require(scene.meshes.count == Count)
    for ref mesh in scene.meshes
    {
        let number = expect StrConv.toU64(mesh.name[8 until mesh.name.count])
        let color  = scene.materials[mesh.primitives[0].material].baseColor
        Swag.require(isNear({color.x, color.y, color.z}, {cast(f32, Count - 1 - number) / Count, 0, 0}, 1e-4))
    }
}

// Each geometry is built once for the models that share its materials, and once more for those that
// show it with others.
#[Swag.TestTag("stress")]
#test
{
    const Count = 2000_u64

    var objects, links: String
    for index in Count
    {
        let geometry = 1_000_000 + index
        objects += Format.toString("""
            Geometry: %, "Geometry::G%", "Mesh" {
                Vertices: *9 {
                    a: %,0,0,1,0,0,0,1,0
                }
                PolygonVertexIndex: *3 {
                    a: 0,1,-3
                }
            }

            """, geometry, index, -cast(s64, index))
        for copy in 3_u32
        {
            let model = (copy + 2) * 1_000_000 + index
            objects += Format.toString("Model: %, \"Model::M%_%\", \"Mesh\" {\n}\n", model, index, copy)
            links   += Format.toString("C: \"OO\",%,0\nC: \"OO\",%,%\nC: \"OO\",%,%\n",
                                       model, geometry, model, copy == 2 ? 2 : 1, model)
        }
    }

    for material in 1 to 2
    {
        objects += Format.toString("Material: %, \"Material::S%\", \"\" {\n}\n", material, material)
    }

    let text  = Format.toString("; FBX 7.4.0 project file\nObjects: {\n%}\nConnections: {\n%}\n", objects, links)
    let scene = expect Scene.decode(cast([..] const u8, text.toString()), "shared.fbx")

    Swag.require(scene.meshes.count == Count * 2)
    var placed: u64
    for ref node in scene.nodes where node.mesh != NoMesh
    {
        let number = expect StrConv.toU64(node.name[1 until node.name.count - 2])
        let copy   = node.name[node.name.count - 1] - '0'
        let part   = ref scene.meshes[node.mesh].primitives[0]
        Swag.require(isNear(part.positions[0], {-cast(f32, number), 0, 0}, 1e-3))
        Swag.require(scene.materials[part.material].name == (copy == 2 ? "S2" : "S1"))
        placed += 1
    }

    Swag.require(placed == Count * 3)
}
