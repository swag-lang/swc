#global private

using Core, Core.Math

// A stage in centimeters with Z up hangs from a node that brings it to meters with Y up; one that
// already has the units of the scene does not.
#test
{
    const Body = """def Xform "World"
                    {
                        double3 xformOp:translate = (100, 200, 300)
                        uniform token[] xformOpOrder = ["xformOp:translate"]
                    }"""
    let scene = expect sceneOfUsda(Body, "upAxis = \"Z\"\nmetersPerUnit = 0.01")
    let world = scene.worldTransforms()
    let node  = nodeNamed(ref scene, "World")
    Swag.require(scene.nodes.count == 2 and scene.roots.count == 1)
    Swag.require(isNear(world[node].transformPoint({}), {1, 3, -2}))

    let plain = expect sceneOfUsda(Body)
    Swag.require(plain.nodes.count == 1 and isNear(plain.nodes[0].translation, {100, 200, 300}))

    // Without a unit, a stage is in centimeters.
    let unknown = expect sceneOfUsda(Body, "")
    Swag.require(isNear(unknown.worldTransforms()[1].transformPoint({}), {1, 2, 3}))
}

// Translations, rotations and scales stay apart; any other stack gives one when it has no shear,
// else a matrix.
#test
{
    let scene  = expect sceneOfUsda("""def Xform "Simple"
                                      {
                                          double3 xformOp:translate = (1, 2, 3)
                                          float3 xformOp:rotateXYZ = (90, 0, 90)
                                          float3 xformOp:scale = (1, -2, 3)
                                          uniform token[] xformOpOrder = ["xformOp:translate", "xformOp:rotateXYZ", "xformOp:scale"]
                                      }

                                      def Xform "Pivot"
                                      {
                                          float3 xformOp:translate:pivot = (1, 0, 0)
                                          float xformOp:rotateZ:spin = 90
                                          uniform token[] xformOpOrder = ["xformOp:translate:pivot", "xformOp:rotateZ:spin", "!invert!xformOp:translate:pivot"]
                                      }

                                      def Xform "Shear"
                                      {
                                          float3 xformOp:scale = (2, 1, 1)
                                          float xformOp:rotateZ = 45
                                          uniform token[] xformOpOrder = ["xformOp:scale", "xformOp:rotateZ"]
                                      }

                                      def Xform "Matrix"
                                      {
                                          matrix4d xformOp:transform = ((0, 2, 0, 0), (-2, 0, 0, 0), (0, 0, 2, 0), (5, 6, 7, 1))
                                          uniform token[] xformOpOrder = ["xformOp:transform"]
                                      }

                                      def Xform "Orient"
                                      {
                                          quatf xformOp:orient = (0.70710678, 0, 0, 0.70710678)
                                          uniform token[] xformOpOrder = ["xformOp:orient"]
                                      }""")
    let simple = ref scene.nodes[nodeNamed(ref scene, "Simple")]
    Swag.require(not simple.hasMatrix and simple.scale == Vector3{1, -2, 3})

    // X turns first: +Y goes to +Z, which the turn about Z leaves.
    Swag.require(isNear(simple.rotation.rotate({0, 1, 0}), {0, 0, 1}) and isNear(simple.rotation.rotate({1, 0, 0}), {0, 1, 0}))

    let pivot = ref scene.nodes[nodeNamed(ref scene, "Pivot")]
    Swag.require(not pivot.hasMatrix and isNear(pivot.localTransform().transformPoint({2, 0, 0}), {1, 1, 0}))

    let shear = ref scene.nodes[nodeNamed(ref scene, "Shear")]
    let half  = Math.sqrt(0.5_f32)
    Swag.require(shear.hasMatrix and isNear(shear.localTransform().transformPoint({1, 0, 0}), {2 * half, half, 0}))

    let matrix = ref scene.nodes[nodeNamed(ref scene, "Matrix")]
    Swag.require(not matrix.hasMatrix and isNear(matrix.scale, {2, 2, 2}) and isNear(matrix.translation, {5, 6, 7}))
    Swag.require(isNear(matrix.rotation.rotate({1, 0, 0}), {0, 1, 0}))

    let orient = ref scene.nodes[nodeNamed(ref scene, "Orient")]
    Swag.require(isNear(orient.rotation.rotate({1, 0, 0}), {0, 1, 0}))
}

// A prim that resets the stack ignores its ancestors, but not the units of the stage.
#test
{
    let scene = expect sceneOfUsda("""def Xform "Parent"
                                      {
                                          double3 xformOp:translate = (10, 0, 0)
                                          uniform token[] xformOpOrder = ["xformOp:translate"]
                                          token visibility = "invisible"

                                          def Xform "Free"
                                          {
                                              double3 xformOp:translate = (0, 1, 0)
                                              uniform token[] xformOpOrder = ["!resetXformStack!", "xformOp:translate"]
                                          }
                                      }""", "metersPerUnit = 2")
    let free  = nodeNamed(ref scene, "Free")
    Swag.require(isNear(scene.worldTransforms()[free].transformPoint({}), {0, 2, 0}))
    Swag.require(not scene.nodes[free].visible and scene.nodes[nodeNamed(ref scene, "Parent")].children.isEmpty())
}

// Guides, proxies, inactive prims, classes and empty scopes leave nothing to draw, and what the
// importer cannot read is listed once.
#test
{
    let scene = expect sceneOfUsda("""def Xform "World"
                                      {
                                          def Cube "Guide" { uniform token purpose = "guide" }
                                          def Xform "Proxies"
                                          {
                                              uniform token purpose = "proxy"
                                              def Cube "Low" {}
                                              def Cube "Forced" { uniform token purpose = "render" }
                                          }
                                          def Cube "Off" (active = false) {}
                                          def Scope "Looks" { def Material "Red" {} }
                                          def HermiteCurves "HairA" {}
                                          def HermiteCurves "HairB" {}
                                          def GeometryLight "Sky" {}
                                      }

                                      class Cube "Template" {}""")
    Swag.require(scene.meshes.count == 1 and scene.nodes[nodeNamed(ref scene, "Forced")].mesh == 0)
    for node in scene.nodes
    {
        Swag.require(node.name != "Off" and
                     node.name != "Looks" and
                     node.name != "Red" and
                     node.name != "Template")
    }

    Swag.require(scene.ignoredExtensions.count == 2)
    Swag.require(scene.ignoredExtensions[0] == "UsdGeomHermiteCurves" and scene.ignoredExtensions[1] == "UsdLuxGeometryLight")
}

// Limits hold, and so does the depth of the hierarchy.
#test
{
    Swag.require(failureOfUsda("def Xform \"A\" { def Xform \"B\" {} }", {maxNodes: 1}).startsWith("USD scene exceeds the limit of 1 nodes"))
    Swag.require(failureOfUsda("def Cube \"A\" {}", {maxVertices: 23}).startsWith("USD scene exceeds the limit of 23 vertices"))
    Swag.require(failureOfUsda("def Cube \"A\" {}", {maxIndices: 35}).startsWith("USD scene exceeds the limit of 35 indices"))
}
