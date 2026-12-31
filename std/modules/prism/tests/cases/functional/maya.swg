#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Quad = #raw """
//Maya ASCII 2024 scene
requires maya "2024";
currentUnit -l centimeter -a degree -t film;
createNode transform -n "room";
    setAttr ".t" -type "double3" 100 0 0;
createNode transform -n "floor" -p "room";
    setAttr ".t" -type "double3" 0 20 0;
    setAttr ".r" -type "double3" 0 0 90;
createNode mesh -n "floorShape" -p "|room|floor";
    setAttr -k off ".v";
    setAttr -s 4 ".vt";
    setAttr ".vt[2:3]" 100 100 0 0 100 0;
    /* Ranges need not be consecutive in the source. */
    setAttr ".vt[0:1]" 0 0 0 100 0 0;
    setAttr ".ed[0:3]" 0 1 0 1 2 0 3 2 0 0 3 0;
    setAttr ".uvst[0].uvsp[0:3]" -type "float2" 0 0 1 0 1 1 0 1;
    setAttr ".clst[0].clsp[0:1]" 1 0 0 1 0 0 1 0.5;
    setAttr ".fc[0]" -type "polyFaces" f 4 0 1 -3 -4 mu 0 4 0 1 2 3 mc 0 4 0 1 0 -1;
createNode script -n "unused";
    setAttr ".b" -type "string" "your code; ignored \"even in quotes\";";
"""

func decode(text: string, options: ImportOptions = {})->Scene fail
    => try Scene.decode(text, "", null, options)

func errorOf(text: string, options: ImportOptions = {})->Swag.Error
{
    var error: Swag.Error
    discard catch decode(text, options) into error
    Swag.require(error.value() != null)
    return error
}

// Content detection, negative edge references, split attributes, source units and corner data.
#test
{
    Swag.require(Scene.canLoad("shape.MA"))
    let scene = expect decode(Quad)
    Swag.require(scene.roots.count == 1 and scene.roots[0] == 0)
    Swag.require(scene.nodes.count == 3 and scene.nodes[0].children[0] == 1)
    Swag.require(scene.nodes[1].children[0] == 2 and scene.nodes[2].mesh == 0)
    let matrix = scene.nodes[1].localTransform().multiplied(scene.nodes[0].localTransform())
    let point  = matrix.transformPoint({1, 0, 0})
    Swag.require(Math.abs(point.x - 1) < 1e-5 and Math.abs(point.y - 1.2) < 1e-5)

    let mesh      = ref scene.meshes[0]
    let primitive = ref mesh.primitives[0]
    Swag.require(mesh.name == "floorShape" and primitive.triangleCount() == 2)
    Swag.require(primitive.positions.count == 4 and primitive.positions[2] == Vector3{1, 1, 0})
    Swag.require(primitive.normals[2] == Vector3{0, 0, 1})
    Swag.require(primitive.texCoords()[0] == Vector2{0, 1} and primitive.texCoords()[2] == Vector2{1, 0})
    Swag.require(primitive.colors[1] == Vector4{0, 0, 1, 0.5} and primitive.colors[3] == Vector4{1, 1, 1, 1})
}

#test
{
    for options in [ImportOptions{maxNodes: 2}, {maxVertices: 3}, {maxIndices: 5}, {maxInputBytes: 32}]
    {
        let error = errorOf(Quad, options)
        Swag.require(error.value() is Errors.OverflowError, Errors.message(error.value()))
    }

    var bad: String = Quad
    bad.replace("f 4 0 1 -3 -4", "f 4 0 1 -30 -4")
    let topology = errorOf(bad)
    Swag.require(topology.value() is Errors.InvalidFormatError)
    let incomplete = errorOf(Quad[until Quad.count - 4])
    Swag.require(incomplete.value() is Errors.InvalidFormatError)
}

// A soft edge joins only the normals of its own endpoints. A Z-up root rotates into Y-up space.
#test
{
    const source = #raw """
        //Maya ASCII 2024 scene
        currentUnit -l m;
        upAxis -ax z;
        createNode transform -n "root";
        createNode mesh -n "crease" -p "root";
        setAttr ".vt[0:3]" 0 0 0 1 0 0 0 1 0 0 0 1;
        setAttr ".ed[0:4]" 0 1 1 1 2 0 2 0 0 0 3 0 3 1 0;
        setAttr ".fc[0:1]" -type "polyFaces" f 3 0 1 2 f 3 -1 3 4;
        """
    let scene     = expect decode(source)
    let primitive = ref scene.meshes[0].primitives[0]
    let normals   = ref primitive.normals
    let shared    = 1_f32 / Math.sqrt(2_f32)
    for index in [0_u32, 1, 3, 4]
    {
        Swag.require(Math.abs(normals[index].y - shared) < 1e-5)
        Swag.require(Math.abs(normals[index].z - shared) < 1e-5)
    }

    Swag.require(normals[2] == Vector3{0, 0, 1} and normals[5] == Vector3{0, 1, 0})
    let up = scene.nodes[0].localTransform().transformDirection(Vector3.UnitZ)
    Swag.require(Math.abs(up.y - 1) < 1e-5 and Math.abs(up.z) < 1e-5)
}

// Disabling transform inheritance keeps local pivots and inherited visibility.
#test
{
    const source = #raw """
        //Maya ASCII 2024 scene
        currentUnit -l m;
        createNode transform -n "hidden";
            setAttr ".tx" 10;
            setAttr ".v" no;
        createNode transform -n "panel" -p "hidden";
            setAttr ".it" no;
            setAttr ".ty" 3;
            setAttr ".sx" 2;
            setAttr ".rz" 90;
            setAttr ".sp" -type "double3" 1 0 0;
            setAttr ".rp" -type "double3" 1 0 0;
        createNode mesh -n "panelShape" -p "panel";
            setAttr ".vt[0:2]" 0 0 0 1 0 0 0 1 0;
            setAttr ".ed[0:2]" 0 1 0 1 2 0 2 0 0;
            setAttr ".fc[0]" -type "polyFaces" f 3 0 1 2;
        """
    let scene = expect decode(source)
    Swag.require(scene.roots.toSlice() == [0_u32, 1])
    Swag.require(scene.nodes[0].children.isEmpty())
    Swag.require(not scene.nodes[1].visible and scene.nodes[1].children.toSlice() == [2_u32])

    let transforms = scene.worldTransforms()
    Swag.require(transforms[2].transformPoint({}).isEqualEpsilon({1, 1, 0}, 1e-5))
    Swag.require(transforms[2].transformPoint({1, 0, 0}).isEqualEpsilon({1, 3, 0}, 1e-5))
}
