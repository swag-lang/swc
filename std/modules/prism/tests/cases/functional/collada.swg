#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

const Asset = "<asset><unit meter=\"1\"/><up_axis>Y_UP</up_axis></asset>"

// Four positions of a unit square, the second triangle of which shares two.
const SquareSource = "<source id=\"p\"><float_array id=\"pa\" count=\"12\">0 0 0  1 0 0  1 1 0  0 1 0</float_array><technique_common><accessor source=\"#pa\" count=\"4\" stride=\"3\"><param name=\"X\" type=\"float\"/><param name=\"Y\" type=\"float\"/><param name=\"Z\" type=\"float\"/></accessor></technique_common></source><vertices id=\"v\"><input semantic=\"POSITION\" source=\"#p\"/></vertices>"

func joined(parts: string...)->String
{
    var result: #returntype
    for part in parts
    {
        result += part
    }

    return result
}

func document(body: string, asset = Asset)->String
    => joined("<?xml version=\"1.0\"?><COLLADA xmlns=\"http://www.collada.org/2005/11/COLLADASchema\" version=\"1.4.1\">", asset, body, "</COLLADA>")

// A document that places the mesh holding `mesh`, with the elements `extra` beside its library.
func placed(mesh: string, extra: string = "", bind: string = "", asset = Asset)->String
    => document(Format.toString("<library_geometries><geometry id=\"g\" name=\"Shape\"><mesh>%</mesh></geometry></library_geometries>%<library_visual_scenes><visual_scene id=\"s\"><node id=\"n\" name=\"Holder\"><instance_geometry url=\"#g\">%</instance_geometry></node></visual_scene></library_visual_scenes><scene><instance_visual_scene url=\"#s\"/></scene>", mesh, extra, bind), asset)

func load(text: string, options: ImportOptions = {})->Scene fail => try Scene.decode(text, "scene.dae", options: options)

func requireFailure!{T}(text, reason: string, options: ImportOptions = {}, location = #callerlocation)
{
    var error: Swag.Error
    discard catch load(text, options) into error
    Swag.require(error.value() is T, text, location)
    let message = Errors.message(error.value())
    Swag.require(Utf8.contains(message, reason), message, location)
}

func isNear(a, b: Vector3)->bool => a.isEqualEpsilon(b, 1e-4)

// Returns the area of the triangles of a primitive, along their normal.
func areaOf(primitive: *const Primitive)->Vector3
{
    var result: #returntype
    for triangle in primitive.triangleCount()
    {
        let a = primitive.positions[primitive.indices[triangle * 3]]
        let b = primitive.positions[primitive.indices[triangle * 3 + 1]]
        let c = primitive.positions[primitive.indices[triangle * 3 + 2]]
        result += (b - a).cross(c - a) / 2
    }

    return result
}

// Every kind of face covers the same square, turns the same way and shares its vertices.
#test
{
    const Input = "<input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/>"
    let faces = ["<triangles count=\"2\">%<p>0 1 2 0 2 3</p></triangles>",
                 "<triangles count=\"2\">%<p>0 1 2</p><p>0 2 3</p></triangles>",
                 "<polylist count=\"1\">%<vcount>4</vcount><p>0 1 2 3</p></polylist>",
                 "<polygons count=\"1\">%<p>0 1 2 3</p></polygons>",
                 "<trifans count=\"1\">%<p>0 1 2 3</p></trifans>",
                 "<tristrips count=\"1\">%<p>0 1 3 2</p></tristrips>"]
    for face in faces
    {
        let mesh  = joined(SquareSource, Format.toString(face, Input).toString())
        let scene = expect load(placed(mesh))
        let part  = ref scene.meshes[0].primitives[0]
        Swag.require(part.positions.count == 4 and part.triangleCount() == 2, face)
        Swag.require(isNear(areaOf(part), {0, 0, 1}), face)
        Swag.require(scene.nodes.count == 1 and
                     scene.nodes[0].name == "Holder" and
                     scene.meshes[0].name == "Shape")
    }
}

// The hole of a polygon stays open, whichever way it turns.
#test
{
    const Source = "<source id=\"p\"><float_array id=\"pa\" count=\"24\">0 0 0 4 0 0 4 4 0 0 4 0 1 1 0 3 1 0 3 3 0 1 3 0</float_array><technique_common><accessor source=\"#pa\" count=\"8\" stride=\"3\"/></technique_common></source><vertices id=\"v\"><input semantic=\"POSITION\" source=\"#p\"/></vertices>"
    for hole in ["4 5 6 7", "7 6 5 4"]
    {
        let faces = Format.toString("<polygons count=\"1\"><input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/><ph><p>0 1 2 3</p><h>%</h></ph></polygons>", hole)
        let scene = expect load(placed(joined(Source, faces)))
        let part  = ref scene.meshes[0].primitives[0]
        Swag.require(isNear(areaOf(part), {0, 0, 12}))
        for triangle in part.triangleCount()
        {
            let center = (part.positions[part.indices[triangle * 3]] + part.positions[part.indices[triangle * 3 + 1]] + part.positions[part.indices[triangle * 3 + 2]]) / 3
            Swag.require(not (center.x > 1.01 and center.x < 2.99 and center.y > 1.01 and center.y < 2.99))
        }
    }
}

// Corners read each input at its own offset, an accessor skips the parameters without a name, and
// the V of the file points up.
#test
{
    const Sources = "<source id=\"t\"><float_array id=\"ta\" count=\"13\">9 0 0 7 1 0 7 1 1 7 0 0.25 7</float_array><technique_common><accessor source=\"#ta\" offset=\"1\" count=\"4\" stride=\"3\"><param name=\"S\" type=\"float\"/><param name=\"T\" type=\"float\"/><param type=\"float\"/></accessor></technique_common></source><source id=\"c\"><float_array id=\"ca\" count=\"6\">1 0 0 0 0 1</float_array><technique_common><accessor source=\"#ca\" count=\"2\" stride=\"3\"><param name=\"R\" type=\"float\"/><param name=\"G\" type=\"float\"/><param name=\"B\" type=\"float\"/></accessor></technique_common></source><source id=\"m\"><float_array id=\"ma\" count=\"3\">0 0 2</float_array><technique_common><accessor source=\"#ma\" count=\"1\" stride=\"3\"/></technique_common></source>"
    const Faces   = "<polylist count=\"1\"><input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/><input semantic=\"NORMAL\" source=\"#m\" offset=\"1\"/><input semantic=\"COLOR\" source=\"#c\" offset=\"2\"/><input semantic=\"TEXCOORD\" source=\"#t\" offset=\"3\" set=\"1\"/><vcount>4</vcount><p>0 0 0 0 1 0 0 1 2 0 1 2 3 0 1 3</p></polylist>"
    let scene = expect load(placed(joined(SquareSource, Sources, Faces)))
    let part  = ref scene.meshes[0].primitives[0]
    for position, index in part.positions
    {
        Swag.require(part.normals[index] == Vector3.UnitZ)
        Swag.require(part.colors[index] == (position.y > 0 ? Vector4{0, 0, 1, 1} : Vector4{1, 0, 0, 1}))
        let height = position.x == 0 and position.y == 1 ? 0.25_f32 : position.y
        Swag.require(part.texCoords()[index] == Vector2{position.x, 1 - height})
    }
}

// Lines become segments of the mesh.
#test
{
    const Input = "<input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/>"
    let lines  = expect load(placed(joined(SquareSource, Format.toString("<lines count=\"2\">%<p>0 1 2 3</p></lines>", Input).toString())))
    let strips = expect load(placed(joined(SquareSource, Format.toString("<linestrips count=\"1\">%<p>0 1 2 3</p></linestrips>", Input).toString())))
    Swag.require(lines.meshes[0].primitives.isEmpty() and lines.meshes[0].marks[0].kind == .Lines)
    Swag.require(lines.meshes[0].marks[0].count() == 2 and strips.meshes[0].marks[0].count() == 3)
}

// The transform elements of a node apply from the last to the first, and nodes nest and repeat.
#test
{
    const Nodes = "<library_nodes><node id=\"shared\"><translate>0 0 5</translate><node id=\"inner\"><scale>2 2 2</scale></node></node></library_nodes><library_visual_scenes><visual_scene id=\"s\"><node id=\"a\"><translate>1 2 3</translate><rotate>0 0 1 90</rotate><scale>2 3 4</scale><instance_node url=\"#shared\"/><node id=\"b\"><matrix>1 0 0 7 0 1 0 8 0 0 1 9 0 0 0 1</matrix></node><instance_node url=\"#shared\"/></node><node id=\"look\"><lookat>0 0 10 0 0 0 0 1 0</lookat></node><node id=\"side\"><lookat>10 0 0 0 0 0 0 1 0</lookat></node><node id=\"shear\"><skew>45 0 1 0 1 0 0</skew></node></visual_scene></library_visual_scenes>"
    let scene = expect load(document(Nodes))
    let world = scene.worldTransforms()
    Swag.require(scene.nodes.count == 9 and scene.roots.count == 4)
    Swag.require(scene.nodes[1].name == "shared" and
                 scene.nodes[2].name == "inner" and
                 scene.nodes[3].name == "b" and
                 scene.nodes[5].name == "inner")
    Swag.require(isNear(world[0].transformPoint({1, 0, 0}), {1, 4, 3}) and isNear(world[0].transformPoint({0, 1, 0}), {-2, 2, 3}))
    Swag.require(isNear(world[1].transformPoint({}), {1, 2, 23}) and isNear(world[3].transformPoint({}), {-23, 16, 39}))
    Swag.require(isNear(world[6].transformPoint({0, 0, -10}), {}) and isNear(world[7].transformPoint({0, 0, -10}), {}))
    Swag.require(isNear(world[7].transformPoint({1, 0, 0}), {10, 0, -1}))

    // The vector along Y leans toward X, and X does not move.
    Swag.require(isNear(world[8].transformPoint({0, 1, 0}), {1, 1, 0}) and isNear(world[8].transformPoint({1, 0, 0}), {1, 0, 0}))
}

// Node chains import up to the stated depth, one limit above it, whatever the XML nesting is.
#test
{
    func chain(count: u32)->String
    {
        var nodes = String.from("<library_visual_scenes><visual_scene id=\"s\">")
        for _ in count
        {
            nodes += "<node type=\"JOINT\"><translate>1 0 0</translate>"
        }

        nodes += "<extra><technique><visibility>1</visibility></technique></extra>"
        for _ in count
        {
            nodes += "</node>"
        }

        nodes += "</visual_scene></library_visual_scenes>"
        return document(nodes)
    }

    for count in [500_u32, 1024]
    {
        let scene = expect load(chain(count))
        let world = scene.worldTransforms()
        Swag.require(scene.nodes.count == count)
        Swag.require(isNear(world[count - 1].transformPoint({}), {cast(f32, count), 0, 0}))
    }

    for count in [1025_u32, 4000]
    {
        requireFailure!{Errors.OverflowError}(chain(count), "COLLADA nodes are nested deeper than the limit of 1024")
    }
}

// A root node brings the document to meters with Y up.
#test
{
    const Mesh = "<triangles count=\"2\"><input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/><p>0 1 2 0 2 3</p></triangles>"
    let expected = [{up: "X_UP", x: Vector3{0, 0.01, 0}, y: Vector3{-0.01, 0, 0}},
                    {up: "Y_UP", x: Vector3{0.01, 0, 0}, y: Vector3{0, 0.01, 0}},
                    {up: "Z_UP", x: Vector3{0.01, 0, 0}, y: Vector3{0, 0, -0.01}}]
    for item in expected
    {
        let asset = Format.toString("<asset><unit name=\"centimeter\" meter=\"0.01\"/><up_axis>%</up_axis></asset>", item.up)
        let scene = expect load(placed(joined(SquareSource, Mesh), asset: asset))
        let world = scene.worldTransforms()
        Swag.require(scene.nodes.count == 2 and scene.nodes[1].mesh == 0)
        Swag.require(world[1].transformPoint(Vector3.UnitX).isEqualEpsilon(item.x, 1e-6), item.up)
        Swag.require(world[1].transformPoint(Vector3.UnitY).isEqualEpsilon(item.y, 1e-6), item.up)
    }
}

// Lights and cameras keep the values of the file, in the units of a scene.
#test
{
    const Body = "<library_lights><light id=\"spot\" name=\"Lamp\"><technique_common><spot><color>1 0.5 0.25</color><constant_attenuation>0</constant_attenuation><quadratic_attenuation>0.5</quadratic_attenuation><falloff_angle>60</falloff_angle><falloff_exponent>0</falloff_exponent></spot></technique_common></light><light id=\"sun\"><technique_common><directional><color>2 2 2</color></directional></technique_common></light><light id=\"all\"><technique_common><ambient><color>1 1 1</color></ambient></technique_common></light></library_lights><library_cameras><camera id=\"wide\"><optics><technique_common><perspective><xfov>90</xfov><aspect_ratio>2</aspect_ratio><znear>1</znear><zfar>100</zfar></perspective></technique_common></optics></camera><camera id=\"flat\"><optics><technique_common><orthographic><xmag>4</xmag><aspect_ratio>2</aspect_ratio><znear>1</znear><zfar>10</zfar></orthographic></technique_common></optics></camera></library_cameras><library_visual_scenes><visual_scene><node><instance_light url=\"#spot\"/><instance_light url=\"#sun\"/><instance_light url=\"#all\"/><instance_camera url=\"#wide\"/></node><node><instance_camera url=\"#flat\"/></node></visual_scene></library_visual_scenes>"
    let scene = expect load(document(Body, "<asset><unit meter=\"0.1\"/></asset>"))
    let spot  = scene.lights[0]
    Swag.require(scene.lights.count == 2 and scene.cameras.count == 2 and spot.name == "Lamp")
    Swag.require(spot.kind == .Spot and
                 spot.color == Vector3{1, 0.5, 0.25} and
                 Math.abs(spot.intensity - 0.02) < 1e-6)
    Swag.require(Math.abs(Math.toDegrees(spot.outerConeAngle.radians) - 30) < 1e-3 and Math.abs(Math.toDegrees(spot.innerConeAngle.radians) - 30) < 1e-3)
    Swag.require(scene.lights[1].kind == .Directional and scene.lights[1].color == Vector3{2, 2, 2})
    Swag.require(scene.ignoredExtensions.count == 1 and scene.ignoredExtensions[0] == "COLLADA ambient light")

    let wide = scene.cameras[0]
    let flat = scene.cameras[1]
    Swag.require(Math.abs(Math.tan(wide.verticalFov.radians / 2) - 0.5) < 1e-5 and wide.aspect == 2)
    Swag.require(Math.abs(wide.nearPlane - 0.1) < 1e-6 and Math.abs(wide.farPlane - 10) < 1e-5)
    Swag.require(flat.kind == .Orthographic and
                 Math.abs(flat.xMagnify - 0.4) < 1e-6 and
                 Math.abs(flat.yMagnify - 0.2) < 1e-6)
}

// The document can use other encodings, comments, CDATA sections and prefixes, and lack a scene.
#test
{
    const Mesh = "<library_geometries><geometry id=\"g&amp;\" name=\"&#xE9;t&eacute;\"/></library_geometries>"
    requireFailure!{Errors.InvalidFormatError}(document(Mesh), "entity")

    let body  = "<!-- one --><library_geometries><geometry id=\"g\" name=\"&#xE9;\"><mesh><source id=\"p\"><float_array id=\"pa\">0 0 0 <!-- two -->1 0 0<![CDATA[ 0 1 ]]>0</float_array></source><vertices id=\"v\"><input semantic=\"POSITION\" source=\"#p3\"/></vertices><source id=\"p3\"><float_array id=\"pb\">0 0 0 <!-- two -->1 0 0<![CDATA[ 0 1 ]]>&#48;</float_array><technique_common><accessor source=\"#pb\" count=\"3\" stride=\"3\"/></technique_common></source><triangles><input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/><p>0 1 2</p></triangles></mesh></geometry></library_geometries>"
    let text  = document(body)
    let plain = expect load(text)
    Swag.require(plain.meshes[0].name == "é" and isNear(areaOf(ref plain.meshes[0].primitives[0]), {0, 0, 0.5}))

    var wide: Array!{u8}
    wide.add([0xFF_u8, 0xFE])
    for value in text.toString()
    {
        wide.add([value, 0])
    }

    let decoded = expect Scene.decode(wide.toSlice(), "scene.dae")
    Swag.require(decoded.meshes[0].name == "é" and decoded.triangleCount() == 1)

    var prefixed = text
    prefixed.replace("<COLLADA xmlns=", "<c:COLLADA xmlns:c=")
    prefixed.replace("</COLLADA>", "</c:COLLADA>")
    Swag.require((expect load(prefixed)).triangleCount() == 1)

    var latin: Array!{u8}
    let name = document("<library_geometries><geometry id=\"g\" name=\"?\"/></library_geometries>")
    for value in name.toString()
    {
        latin.add(value == '?' ? 0xE9_u8 : value)
    }

    // The declaration has two question marks of its own.
    var declared: Array!{u8}
    declared.add("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?>")
    declared.add(latin["<?xml version=\"1.0\"?>".count until latin.count])
    Swag.require((expect Scene.decode(declared.toSlice(), "scene.dae")).nodes[0].name == "é")
}

// What a damaged document asks for is refused, and what it does not hold is left out.
#test
{
    const Input = "<input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/>"
    func square(face: string)->String => placed(joined(SquareSource, face))

    requireFailure!{Errors.InvalidFormatError}(square(Format.toString("<triangles>%<p>0 1 4</p></triangles>", Input)), "value 4")
    requireFailure!{Errors.InvalidFormatError}(square(Format.toString("<triangles>%<p>0 1 -1</p></triangles>", Input)), "value -1")
    requireFailure!{Errors.InvalidFormatError}(square(Format.toString("<triangles>%<p>0 1 x</p></triangles>", Input)), "malformed integer")
    requireFailure!{Errors.InvalidFormatError}(square(Format.toString("<polylist>%<vcount>5</vcount><p>0 1 2 3</p></polylist>", Input)), "more corners")
    requireFailure!{Errors.InvalidFormatError}(square("<triangles><p>0 1 2</p></triangles>"), "without positions")
    requireFailure!{Errors.OverflowError}(square("<triangles><input semantic=\"VERTEX\" source=\"#v\" offset=\"99999\"/><p>0 1 2</p></triangles>"), "indices per corner")
    requireFailure!{Errors.InvalidFormatError}("<root/>", "<root>")
    requireFailure!{Errors.InvalidFormatError}(document(""), "no nodes")
    requireFailure!{Errors.InvalidFormatError}("<COLLADA><asset></COLLADA>", "does not close")

    let good = square(Format.toString("<triangles>%<p>0 1 2 0 2 3</p></triangles>", Input))
    requireFailure!{Errors.OverflowError}(good, "3 output vertices", {maxVertices: 3})
    requireFailure!{Errors.OverflowError}(good, "5 indices", {maxIndices: 5})
    requireFailure!{Errors.OverflowError}(good, "0 nodes", {maxNodes: 0})

    let missing = expect load(document("<library_visual_scenes><visual_scene><node><instance_geometry url=\"#none\"/><instance_node url=\"other.dae#x\"/></node></visual_scene></library_visual_scenes>"))
    Swag.require(missing.nodes.count == 1 and missing.ignoredExtensions.count == 2)
}

// A source of names is refused wherever numbers are read.
#test
{
    const Names   = "<source id=\"p\"><Name_array id=\"pa\" count=\"4\">a b c d</Name_array><technique_common><accessor source=\"#pa\" count=\"4\" stride=\"1\"/></technique_common></source>"
    const Input   = "<input semantic=\"VERTEX\" source=\"#v\" offset=\"0\"/>"
    const Faces   = "<triangles count=\"1\">%<p>0 1 2</p></triangles>"
    let triangles = Format.toString(Faces, Input)

    // Positions.
    let positions = joined(Names, "<vertices id=\"v\"><input semantic=\"POSITION\" source=\"#p\"/></vertices>", triangles)
    requireFailure!{Errors.InvalidFormatError}(placed(positions), "needs numbers, but holds a <Name_array>")

    // Normals and texture coordinates.
    for semantic in ["NORMAL", "TEXCOORD", "COLOR"]
    {
        let sources = joined(SquareSource, "<source id=\"q\"><IDREF_array id=\"qa\" count=\"4\">a b c d</IDREF_array></source>")
        let input   = Format.toString("%<input semantic=\"%\" source=\"#q\" offset=\"0\"/>", Input, semantic)
        requireFailure!{Errors.InvalidFormatError}(placed(joined(sources, Format.toString(Faces, input).toString())), "holds a <IDREF_array>")
    }

    let flags = joined(SquareSource, "<source id=\"q\"><bool_array id=\"qa\" count=\"4\">true false true false</bool_array></source>")
    let input = joined(Input, "<input semantic=\"NORMAL\" source=\"#q\" offset=\"0\"/>")
    requireFailure!{Errors.InvalidFormatError}(placed(joined(flags, Format.toString(Faces, input).toString())), "holds a <bool_array>")
}

// A node that holds itself, or one above it, is refused.
#test
{
    func visual(nodes: string, library: string = "")->String
        => document(Format.toString("<library_nodes>%</library_nodes><library_visual_scenes><visual_scene>%</visual_scene></library_visual_scenes>", library, nodes))

    const Self = "<node id=\"a\"><instance_node url=\"#a\"/><instance_node url=\"#a\"/><instance_node url=\"#a\"/></node>"
    requireFailure!{Errors.InvalidFormatError}(visual(Self), "\"a\" instantiates itself")

    const Pair = "<node id=\"a\"><node><instance_node url=\"#b\"/></node></node><node id=\"b\"><instance_node url=\"#a\"/></node>"
    requireFailure!{Errors.InvalidFormatError}(visual("<node><instance_node url=\"#a\"/></node>", Pair), "instantiates itself")

    // The same node twice side by side, and again deeper, is no cycle.
    const Shared = "<node id=\"leaf\"/><node id=\"pair\"><instance_node url=\"#leaf\"/><instance_node url=\"#leaf\"/></node>"
    let text  = visual("<node><instance_node url=\"#pair\"/><instance_node url=\"#pair\"/><instance_node url=\"#leaf\"/></node>", Shared)
    let scene = expect load(text)
    Swag.require(scene.nodes.count == 8)
    Swag.require((expect load(text, {maxNodes: 8})).nodes.count == 8)
    requireFailure!{Errors.OverflowError}(text, "7 nodes", {maxNodes: 7})
}

// Instances that double at each level are refused before they fill the memory.
#[Swag.TestTag("stress")]
#test
{
    var library: String
    for level in 21
    {
        library += Format.toString("<node id=\"n%\"><instance_node url=\"#n%\"/><instance_node url=\"#n%\"/></node>", level, level + 1, level + 1)
    }

    library += "<node id=\"n21\"/>"
    let text = document(Format.toString("<library_nodes>%</library_nodes><library_visual_scenes><visual_scene><instance_node url=\"#n0\"/></visual_scene></library_visual_scenes>", library))
    requireFailure!{Errors.OverflowError}(text, "instances exceed the limit")
}
