#global private

using Core, Core.Math

// A character: a skeleton in one place, a mesh in another, two joints and a blend shape.
const Walker = """
            def SkelRoot "Walker"
            {
                float xformOp:rotateZ = 30
                uniform token[] xformOpOrder = ["xformOp:rotateZ"]
                def Skeleton "Skel" ( prepend apiSchemas = ["SkelBindingAPI"] )
                {
                    uniform token[] joints = ["Hip", "Hip/Knee"]
                    uniform matrix4d[] bindTransforms = [( (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 0, 0, 1) ), ( (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 1, 0, 1) )]
                    uniform matrix4d[] restTransforms = [( (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 0, 0, 1) ), ( (1, 0, 0, 0), (0, 1, 0, 0), (0, 0, 1, 0), (0, 1, 0, 1) )]
                    rel skel:animationSource = <%/Anim>
                    double3 xformOp:translate = (0, 0, 2)
                    uniform token[] xformOpOrder = ["xformOp:translate"]
                }
                def SkelAnimation "Anim"
                {
                    uniform token[] joints = ["Hip", "Hip/Knee"]
                    float3[] translations = [(0, 0.5, 0), (0, 1, 0)]
                    quatf[] rotations = [(1, 0, 0, 0), (0.70710677, 0.70710677, 0, 0)]
                    half3[] scales = [(1, 1, 1), (1, 1, 1)]
                    uniform token[] blendShapes = ["wide"]
                    float[] blendShapeWeights = [0.5]
                }
                def Mesh "Body" ( prepend apiSchemas = ["SkelBindingAPI"] )
                {
                    uniform token subdivisionScheme = "none"
                    int[] faceVertexCounts = [3]
                    int[] faceVertexIndices = [0, 1, 2]
                    point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 2, 0)]
                    int[] primvars:skel:jointIndices = [0, 0, 0, 1, 1, 0] ( elementSize = 2
                        interpolation = "vertex" )
                    float[] primvars:skel:jointWeights = [1, 0, 0.5, 0.5, 1, 0] ( elementSize = 2
                        interpolation = "vertex" )
                    rel skel:skeleton = <%/Skel>
                    uniform token[] skel:blendShapes = ["wide"]
                    rel skel:blendShapeTargets = <%/Body/Wide>
                    double3 xformOp:translate = (7, 7, 7)
                    uniform token[] xformOpOrder = ["xformOp:translate"]
                    def BlendShape "Wide"
                    {
                        uniform vector3f[] offsets = [(0, 0, 0), (2, 0, 0), (0, 0, 0)]
                    }
                }
            }
        """

const Crowd = """
        def PointInstancer "Crowd"
        {
            rel prototypes = %
            int[] protoIndices = [0, 0]
            point3f[] positions = [(0, 0, 0), (10, 0, 0)]
            quath[] orientations = [(1, 0, 0, 0), (0.7071, 0, 0.7071, 0)]
            float3[] scales = [(1, 1, 1), (2, 3, 1)]
        %
        }
        """

const Pair = """
            def PointInstancer "Pair"
            {
                rel prototypes = </Crowd/Pair/Walker>
                int[] protoIndices = [0, 0]
                point3f[] positions = [(0, 5, 0), (0, 0, 5)]
                quath[] orientations = [(0.9239, 0, 0, 0.3827), (1, 0, 0, 0)]
        %
            }
        """

func walkerAt(path: string)->String => Format.toString(Walker, path, path, path)

// Requires the meshes named `Body` to draw the triangles of the corners `expected`, in any order.
//
// OpenUSD does not normalize the half-precision rotations of the instances, hence the tolerance.
func requireDrawn(scene: *const Scene, expected: [..] const Vector3)
{
    var drawn: Array!{Vector3}
    for ref node, index in scene.nodes where node.mesh != NoMesh
    {
        Swag.require(node.name == "Body" and node.skin != NoSkin)
        var corners: Array!{Vector3}
        for vertex in 3_u64
        {
            corners.add(deformed(scene, cast(u32, index), vertex))
        }

        // The node that repeats a mesh is at the origin, as the instancer.
        if node.instances.isEmpty()
        {
            drawn.add(corners.toSlice())
        }

        for ref instance in node.instances
        {
            for corner in corners
            {
                drawn.add(instance.transformPoint(corner))
            }
        }
    }

    Swag.require(drawn.count == expected.count)
    for triangle in expected.count / 3
    {
        var isFound = false
        for other in drawn.count / 3
        {
            var isSame = true
            for corner in 3
            {
                isSame = isSame and isNear(drawn[other * 3 + corner], expected[triangle * 3 + corner], 4e-3)
            }

            isFound = isFound or isSame
        }

        Swag.require(isFound)
    }
}

// A skinned prototype takes its pose, then the place of each instance: the points that OpenUSD bakes
// in the prototype, moved by the transforms it computes for the instances.
#test
{
    let scene = expect sceneOfUsda(Format.toString(Crowd, "</Crowd/Walker>", walkerAt("/Crowd/Walker")))
    Swag.require(scene.ignoredExtensions.isEmpty() and scene.skins.count == 1)
    let expected: [6] Vector3 = [
        {-0.25, 0.433, 2}, {1.2321, 1.866, 1.5}, {-0.75, 1.299, 3},
        {11.9995, 1.299, 0.5003}, {11.5002, 5.5981, -2.4633}, {12.999, 3.8971, 1.5003}]
    requireDrawn(ref scene, expected)
}

// The same through an instancer in the prototype, where two instances are sheared or turned.
#test
{
    let pair  = Format.toString(Pair, walkerAt("/Crowd/Pair/Walker"))
    let scene = expect sceneOfUsda(Format.toString(Crowd, "</Crowd/Pair>", pair))
    Swag.require(scene.ignoredExtensions.isEmpty())
    let expected: [12] Vector3 = [
        {-0.483, 5.1293, 2}, {-0.4489, 7.1905, 1.5}, {-1.449, 5.3878, 3},
        {-0.25, 0.433, 7}, {1.2321, 1.866, 6.5}, {-0.75, 1.299, 8},
        {11.9994, 15.3878, 0.9662}, {11.4995, 21.5716, 0.8979}, {12.9987, 16.1635, 2.898},
        {16.9984, 1.299, 0.5014}, {16.4991, 5.5981, -2.4622}, {17.998, 3.8971, 1.5014}]
    requireDrawn(ref scene, expected)
}

// What a prototype cannot repeat is named.
#test
{
    let scene = expect sceneOfUsda("""def PointInstancer "Set"
                                      {
                                          rel prototypes = </Set/Lamp>
                                          int[] protoIndices = [0]
                                          point3f[] positions = [(0, 0, 0)]
                                          def Xform "Lamp"
                                          {
                                              double3 xformOp:translate.timeSamples = {
                                                  0: (0, 0, 0),
                                                  1: (1, 0, 0),
                                              }
                                              uniform token[] xformOpOrder = ["xformOp:translate"]
                                              def Cube "Box" {}
                                              def SphereLight "Bulb" {}
                                          }
                                      }""")
    Swag.require(scene.lights.isEmpty() and scene.ignoredExtensions.count == 2)
    Swag.require(scene.ignoredExtensions.contains(String.from("UsdGeomPointInstancer lights and cameras in prototypes")))
    Swag.require(scene.ignoredExtensions.contains(String.from("UsdGeomPointInstancer animated transforms in prototypes")))
}
