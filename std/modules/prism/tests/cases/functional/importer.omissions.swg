#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Each importer names in `Scene.ignoredExtensions` what a scene it returns lacks of the file.

func load(text, name: string, directory: maybe string = null)->Scene fail
    => try Scene.decode(cast([..] const u8, text), name, directory)

func requireNamed(scene: *const Scene, feature: string, location = #callerlocation)
{
    var names: String
    for ref name in scene.ignoredExtensions
    {
        if name.toString() == feature
        {
            return
        }

        names += Format.toString("[%] ", deref name)
    }

    Swag.require(false, Format.toString("% is not among %", feature, names).toString(), location)
}

#test
{
    // A directory that holds none of the files the document names.
    let directory = testSourceRoot()
    let document  = """
        mtllib absent.mtl
        v 0 0 0
        v 1 0 0
        v 0 1 0
        usemtl paint
        f 1 2 3
        """
    let scene = expect load(document, "model.obj", directory)
    Swag.require(scene.meshes.count == 1)
    requireNamed(ref scene, "OBJ material library 'absent.mtl' that cannot be read")
    requireNamed(ref scene, "OBJ material 'paint' that no library describes")

    // Without a directory, no library can be read at all.
    let memory = expect load(document, "model.obj")
    requireNamed(ref memory, "OBJ material library 'absent.mtl' that cannot be read")
}

#test
{
    let root    = testSourceRoot()
    let folder  = makeTestPath("omissions")
    let library = Path.combine(folder, "look.mtl")
    expect Directory.create(folder)
    defer discard catch Directory.delete(folder, recurse: true)
    expect File.writeAllText(library, """
        newmtl paint
        map_Kd absent.png
        map_Ka ambient.png
        disp height.png
        """)

    let scene = expect load("""
        mtllib look.mtl
        v 0 0 0
        v 1 0 0
        v 0 1 0
        vt 0 0
        vt 1 0
        vt 0 1
        usemtl paint
        f 1/1 2/2 3/3
        """, "model.obj", folder)
    requireNamed(ref scene, "OBJ texture 'absent.png' that cannot be read")
    requireNamed(ref scene, "OBJ map_ka texture")
    requireNamed(ref scene, "OBJ disp texture")
}

#test
{
    let scene = expect load("""
        solid part
        color 1 0 0
        facet normal 0 0 1
        outer loop
        vertex 0 0 0
        vertex 1 0 0
        vertex 0 1 0
        endloop
        endfacet
        endsolid part
        """, "part.stl")
    Swag.require(scene.meshes.count == 1)
    requireNamed(ref scene, "STL color statements of a text file")
}

#test
{
    let scene = expect load("""
        ply
        format ascii 1.0
        comment TextureFile absent.png
        element vertex 3
        property float x
        property float y
        property float z
        property float s
        property float t
        property float intensity
        element face 1
        property list uchar int vertex_indices
        element edge 1
        property int vertex1
        property int vertex2
        end_header
        0 0 0 0 0 0.5
        1 0 0 1 0 0.5
        0 1 0 0 1 0.5
        3 0 1 2
        0 1
        """, "scan.ply", testSourceRoot())
    requireNamed(ref scene, "PLY texture 'absent.png' that cannot be read")
    requireNamed(ref scene, "PLY element 'edge'")
    requireNamed(ref scene, "PLY vertex intensity")
}

#test
{
    let splats = expect load("""
        ply
        format ascii 1.0
        element vertex 1
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        property float f_rest_0
        property float opacity
        property float scale_0
        property float rot_0
        end_header
        0 0 0 0 0 0 0 1 1 1
        """, "splats.ply")
    requireNamed(ref splats, "PLY Gaussian splat opacities, sizes and orientations")
    requireNamed(ref splats, "PLY Gaussian splat view-dependent colors")
}

#test
{
    let scene = expect load("""
        {
            "asset": {"version": "2.0"},
            "buffers": [{"byteLength": 36, "uri": "data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAA"}],
            "bufferViews": [{"buffer": 0, "byteLength": 36}],
            "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0]}],
            "meshes": [{"primitives": [{
                "attributes": {"POSITION": 0, "JOINTS_4": 0, "WEIGHTS_4": 0},
                "targets": [{"POSITION": 0, "COLOR_0": 0, "TEXCOORD_0": 0}]}]}],
            "nodes": [{"mesh": 0}],
            "scenes": [{"nodes": [0]}]
        }
        """, "model.gltf")
    requireNamed(ref scene, "glTF joint influences beyond JOINTS_3")
    requireNamed(ref scene, "glTF morph target colors")
    requireNamed(ref scene, "glTF morph target texture coordinates")
}

#test
{
    let scene = expect load("""
        <?xml version="1.0"?>
        <COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
        <asset><up_axis>Y_UP</up_axis></asset>
        <library_images><image id="i"><init_from>absent.png</init_from></image></library_images>
        <library_effects><effect id="e"><profile_COMMON><technique sid="t"><lambert><diffuse><texture texture="i" texcoord="uv"/></diffuse></lambert></technique></profile_COMMON></effect></library_effects>
        <library_materials><material id="m" name="Paint"><instance_effect url="#e"/></material></library_materials>
        <library_geometries><geometry id="g"><mesh>
            <source id="p"><float_array id="pa" count="9">0 0 0 1 0 0 0 1 0</float_array><technique_common><accessor source="#pa" count="3" stride="3"><param name="X" type="float"/><param name="Y" type="float"/><param name="Z" type="float"/></accessor></technique_common></source>
            <vertices id="v"><input semantic="POSITION" source="#p"/></vertices>
            <triangles count="1" material="a"><input semantic="VERTEX" source="#v" offset="0"/><p>0 1 2</p></triangles>
            <triangles count="1" material="b"><input semantic="VERTEX" source="#v" offset="0"/><p>0 2 1</p></triangles>
        </mesh></geometry></library_geometries>
        <library_visual_scenes><visual_scene id="s"><node id="n">
            <instance_geometry url="#g"><bind_material><technique_common>
                <instance_material symbol="a" target="#m"/>
                <instance_material symbol="b" target="#gone"/>
            </technique_common></bind_material></instance_geometry>
            <instance_node url="#nowhere"/>
        </node></visual_scene></library_visual_scenes>
        <scene><instance_visual_scene url="#s"/></scene>
        </COLLADA>
        """, "scene.dae", testSourceRoot())
    Swag.require(scene.meshes.count == 1)
    requireNamed(ref scene, "COLLADA texture 'absent.png' that cannot be read")
    requireNamed(ref scene, "COLLADA material '#gone' that the document does not define")
    requireNamed(ref scene, "COLLADA instance of '#nowhere' that the document does not define")
}

#test
{
    let scene = expect load("""
        ; FBX 7.4.0 project file
        Objects: {
        Geometry: 10, "Geometry::G", "Mesh" {
         Vertices: *9 {
             a: 0,0,0,1,0,0,0,1,0
         }
         PolygonVertexIndex: *3 {
             a: 0,1,-3
         }
         LayerElementUV: 0 {
             MappingInformationType: "ByVertice"
             ReferenceInformationType: "Direct"
             UV: *6 {
                 a: 0,0,1,0,0,1
             }
         }
        }
        Model: 20, "Model::M", "Mesh" {
        }
        Model: 21, "Model::Target", "Null" {
        }
        Material: 40, "Material::Paint", "" {
        }
        Texture: 50, "Texture::T", "" {
         RelativeFilename: "textures/absent.png"
        }
        Deformer: 60, "Deformer::Cache", "VertexCacheDeformer" {
        }
        Constraint: 70, "Constraint::Follow", "Parent-Child" {
        }
        }
        Connections: {
         C: "OO",10,20
         C: "OO",20,0
         C: "OO",21,0
         C: "OP",21,20,"LookAtProperty"
         C: "OO",40,20
         C: "OP",50,40,"DiffuseColor"
         C: "OO",60,10
        }
        """, "model.fbx", testSourceRoot())
    requireNamed(ref scene, "FBX texture 'absent.png' that cannot be read")
    requireNamed(ref scene, "FBX VertexCacheDeformer deformer")
    requireNamed(ref scene, "FBX Parent-Child constraint")
    requireNamed(ref scene, "FBX LookAtProperty targets of cameras and lights")
}

#test
{
    let scene = expect sceneOfUsda("""
        def Mesh "Painted"
        {
            int[] faceVertexCounts = [3]
            int[] faceVertexIndices = [0, 1, 2]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
            texCoord2f[] primvars:st = [(0, 0), (1, 0), (0, 1)] (interpolation = "vertex")
            rel material:binding = </Paint>
        }

        def Mesh "Orphan"
        {
            int[] faceVertexCounts = [3]
            int[] faceVertexIndices = [0, 1, 2]
            point3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]
            rel material:binding = </Gone>
        }

        def Material "Paint"
        {
            token outputs:surface.connect = </Paint/Surface.outputs:surface>

            def Shader "Surface"
            {
                uniform token info:id = "UsdPreviewSurface"
                color3f inputs:diffuseColor.connect = </Paint/Image.outputs:rgb>
                token outputs:surface
            }

            def Shader "Image"
            {
                uniform token info:id = "UsdUVTexture"
                asset inputs:file = @absent.png@
                float3 outputs:rgb
            }
        }
        """)
    requireNamed(ref scene, "USD texture 'absent.png' that cannot be read")
    requireNamed(ref scene, "USD material '/Gone' that the stage does not define")
}
