#global private

using Core, Core.Math

// A quad that crosses itself: its second and fourth edges meet inside both.
const BowObj = "o bow\nv 0 0 0\nv 2 2 0\nv 2 0 0\nv 0 1 0\nf 1 2 3 4\n"
const BowPly = "ply\nformat ascii 1.0\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n2 2 0\n2 0 0\n0 1 0\n4 0 1 2 3\n"
const BowStl = "solid bow\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 2 2 0\nvertex 2 0 0\nvertex 0 1 0\nendloop\nendfacet\nendsolid bow\n"

const BowDae = #raw """
    <?xml version="1.0"?><COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
    <asset><unit meter="1"/><up_axis>Y_UP</up_axis></asset>
    <library_geometries><geometry id="g" name="bow"><mesh>
    <source id="p"><float_array id="pa" count="12">0 0 0  2 2 0  2 0 0  0 1 0</float_array><technique_common>
    <accessor source="#pa" count="4" stride="3"><param name="X" type="float"/><param name="Y" type="float"/><param name="Z" type="float"/></accessor>
    </technique_common></source><vertices id="v"><input semantic="POSITION" source="#p"/></vertices>
    <polylist count="1"><input semantic="VERTEX" source="#v" offset="0"/><vcount>4</vcount><p>0 1 2 3</p></polylist>
    </mesh></geometry></library_geometries>
    <library_visual_scenes><visual_scene id="s"><node id="n" name="Holder"><instance_geometry url="#g"/></node></visual_scene></library_visual_scenes>
    <scene><instance_visual_scene url="#s"/></scene></COLLADA>
    """

const BowMaya = #raw """
    //Maya ASCII 2024 scene
    createNode transform -n "bow";
    createNode mesh -n "bowShape" -p "bow";
        setAttr ".vt[0:3]" 0 0 0 2 2 0 2 0 0 0 1 0;
        setAttr ".ed[0:3]" 0 1 0 1 2 0 2 3 0 3 0 0;
        setAttr ".fc[0]" -type "polyFaces" f 4 0 1 2 3;
    """

// Returns a USD mesh of `count` separate quads, those numbered in `crossed` crossing themselves.
func usdQuads(count: u32, crossed: [..] const u32)->String
{
    var counts, indices, points: String
    for quad in count
    {
        let x = quad * 3
        counts  += "4, "
        indices += Format.toString("%, %, %, %, ", quad * 4, quad * 4 + 1, quad * 4 + 2, quad * 4 + 3)
        if Slice.contains(crossed, quad)
        {
            points += Format.toString("(%, 0, 0), (%, 2, 0), (%, 0, 0), (%, 1, 0), ", x, x + 2, x + 2, x)
        }
        else
        {
            points += Format.toString("(%, 0, 0), (%, 0, 0), (%, 1, 0), (%, 1, 0), ", x, x + 1, x + 1, x)
        }
    }

    return Format.toString(#raw """
        #usda 1.0
        def Mesh "bow"
        {
            int[] faceVertexCounts = [%]
            int[] faceVertexIndices = [%]
            point3f[] points = [%]
            uniform token subdivisionScheme = "none"
        }
        """, counts, indices, points)
}

// Returns an FBX mesh of `count` separate quads, those numbered in `crossed` crossing themselves.
func fbxQuads(count: u32, crossed: [..] const u32)->String
{
    var indices, points: String
    for quad in count
    {
        let x     = quad * 3
        if quad
        {
            indices += ","
            points  += ","
        }

        indices += Format.toString("%,%,%,%", quad * 4, quad * 4 + 1, quad * 4 + 2, -cast(s32, quad * 4 + 4))
        if Slice.contains(crossed, quad)
        {
            points += Format.toString("%,0,0,%,2,0,%,0,0,%,1,0", x, x + 2, x + 2, x)
        }
        else
        {
            points += Format.toString("%,0,0,%,0,0,%,1,0,%,1,0", x, x + 1, x + 1, x)
        }
    }

    return Format.toString("; FBX 7.4.0 project file\nObjects: {\nGeometry: 100, \"Geometry::bow\", \"Mesh\" {\nVertices: *% {\na: %\n}\nPolygonVertexIndex: *% {\na: %\n}\n}\nModel: 200, \"Model::bow\", \"Mesh\" {\n}\n}\nConnections: {\nC: \"OO\",200,0\nC: \"OO\",100,200\n}\n",
                           count * 12, points, count * 4, indices)
}

// A lenient import keeps what was cut and lists the mesh. A strict one names the mesh and the face.
func requireDiagnosed(source: string, fileName, feature, face: string, location = #callerlocation)
{
    let scene = expect Scene.decode(source, fileName)
    Swag.require(scene.ignoredExtensions.contains(String.from(feature)), feature, location)

    var error: Swag.Error
    discard catch Scene.decode(source, fileName, options: {rejectPolygonFallback: true}) into error
    Swag.require(error.value() is Errors.InvalidFormatError, fileName, location)
    let message = Errors.message(error.value())
    Swag.require(Utf8.contains(message, face) and Utf8.contains(message, "crosses itself"), message, location)
}

#[Swag.TestTag("polygonfallback")]
#test
{
    requireDiagnosed(BowObj, "bow.obj", "approximate triangulation of OBJ mesh 'bow'", "OBJ mesh 'bow' face 0")
    requireDiagnosed(BowPly, "bow.ply", "approximate triangulation of PLY polygons", "PLY mesh '' face 0")
    requireDiagnosed(BowStl, "bow.stl", "approximate triangulation of STL mesh 'bow'", "STL mesh 'bow' face 0")
    requireDiagnosed(BowDae, "bow.dae", "approximate triangulation of COLLADA mesh 'bow'", "COLLADA mesh 'bow' face 0")
    requireDiagnosed(BowMaya, "bow.ma", "approximate triangulation of Maya mesh 'bowShape'", "Maya mesh 'bowShape' face 0")
}

// USD and FBX cut small meshes in order and large ones in tasks: both report the first face.
#[Swag.TestTag("polygonfallback")]
#test
{
    let one: [?] u32 = [1]
    requireDiagnosed(usdQuads(3, one), "bow.usda", "approximate triangulation of USD mesh 'bow'", "USD mesh 'bow' face 1")
    requireDiagnosed(fbxQuads(3, one), "bow.fbx", "approximate triangulation of FBX mesh 'bow'", "FBX mesh 'bow' face 1")

    let many: [?] u32 = [9001, 19000]
    requireDiagnosed(usdQuads(20000, many), "bow.usda", "approximate triangulation of USD mesh 'bow'", "USD mesh 'bow' face 9001")
    requireDiagnosed(fbxQuads(20000, many), "bow.fbx", "approximate triangulation of FBX mesh 'bow'", "FBX mesh 'bow' face 9001")
}

// Simple outlines, concave or bridged to a hole, pass a strict import, and the OBJ handler hears
// of a crossing face before the import is rejected.
#[Swag.TestTag("polygonfallback")]
#test
{
    const Arrow = "v 0 0 0\nv 2 -2 0\nv 0 3 0\nv -2 -2 0\nf 1 2 3 4\n"
    const Ring  = "v 0 0 0\nv 3 0 0\nv 3 3 0\nv 0 3 0\nv 1 1 0\nv 1 2 0\nv 2 2 0\nv 2 1 0\nf 1 2 3 4 1 5 6 7 8 5\n"
    for source in [Arrow, Ring]
    {
        let scene = expect Scene.decode(source, "simple.obj", options: {rejectPolygonFallback: true})
        Swag.require(scene.ignoredExtensions.isEmpty())
    }

    var reported: u32
    discard expect Scene.decode(BowObj, "bow.obj", options: {onPolygonFallback: func|ref reported|(face: u32, reason: PolygonFallback) fail
    {
        Swag.require(face == 0 and reason == .SelfIntersecting)
        reported += 1
    }})
    Swag.require(reported == 1)
}
