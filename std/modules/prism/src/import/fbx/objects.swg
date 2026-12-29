#global #[Swag.StrictSafety]
#global namespace Fbx

using Core, Core.Math

private const MaxPropertiesScanned = 1024_u32     // Properties of one object searched for a name.

// The name of what a layer of textures over another one loses.
const IgnoredLayers = "FBX texture layers"

// Object zero of an [[ObjectGraph]]: the scene, which files refer to by identifier zero.
const SceneRoot = 0_u32

enum ObjectKind
{
    Other
    Model
    Geometry
    Material
    Texture
    LayeredTexture
    Video
    Attribute
    Deformer
    Stack
    Layer
    CurveNode
    Curve
}

// One entry of the `Objects` section, or a part of one that newer versions store on its own.
struct Object
{
    kind:       ObjectKind
    element:    u32    = Missing
    name:       string = ""          // As stored, with its class.
    class:      string = ""          // Such as `Mesh` or `Cluster`.
    properties: u32    = Missing     // The element listing its properties.
    template:   u32    = Missing     // The element listing the defaults of its type.
    percent:    u32    = Missing     // The property of a model holding the percentage of this shape.
}

// One end of a connection, seen from the other.
struct Link
{
    object:   u32
    property: string = ""     // Property of the owner the object feeds, empty for a plain child.
}

// The objects connected to each object, in file order: those of object `i` are
// `links[starts[i] until starts[i + 1]]`.
private struct LinkTable
{
    starts: Array!{u32}
    links:  Array!{Link}
}

// The objects of a document and the connections between them.
#[Swag.NoCopy]
struct ObjectGraph
{
    #[Swag.View]
    document:      *const Document
    objects:       Array!{Object}
    children:      LinkTable     // Objects connected into each object.
    parents:       LinkTable     // Objects each object is connected into.
    hidesTextures: bool          // Whether a mesh lays a texture over another, which was left out.
}

struct Connection
{
    child, parent: u32
    property:      string
}

func kindOf(section: string)->ObjectKind
{
    switch section
    {
    case "Model":                   return .Model
    case "Geometry":                return .Geometry
    case "Material":                return .Material
    case "Texture":                 return .Texture
    case "LayeredTexture":          return .LayeredTexture
    case "Video":                   return .Video
    case "NodeAttribute":           return .Attribute
    case "Deformer", "SubDeformer": return .Deformer
    case "AnimationStack":          return .Stack
    case "AnimationLayer":          return .Layer
    case "AnimationCurveNode":      return .CurveNode
    case "AnimationCurve":          return .Curve
    default:                        return .Other
    }
}

private impl LinkTable
{
    // Groups `connections` by child or by parent with a counting sort, which keeps their order.
    mtd build(connections: [..] const Connection, objectCount: u64, byParent: bool)
    {
        .starts.resize(objectCount + 1)
        for connection in connections
        {
            .starts[(byParent ? connection.parent : connection.child) + 1] += 1
        }

        for index in objectCount
        {
            .starts[index + 1] += .starts[index]
        }

        var next: Array!{u32}
        next.add(.starts.toSlice())
        .links.resize(connections.count)
        for connection in connections
        {
            let owner = byParent ? connection.parent : connection.child
            .links[next[owner]] = {byParent ? connection.child : connection.parent, connection.property}
            next[owner]         += 1
        }
    }
}

impl ObjectGraph
{
    // Indexes the `Objects` and `Connections` sections. A connection to an object the file does
    // not hold is dropped, as exporters write some to objects they leave out.
    mtd build() fail
        where ends .children.links
        where ends .objects
        where ends .children.starts
        where ends .parents.links
        where ends .parents.starts
    {
        let document = .document
        .objects.add({})
        if document.isNamed()
        {
            try .buildNamed()
            return
        }

        var indices: HashTable!{s64, u32}
        indices.add(0, SceneRoot)

        var types: HashTable!{string, u32}
        var type = document.child(document.child(0, "Definitions"), "ObjectType")
        while type != Missing
        {
            if not types.contains(document.text(type))
            {
                types.add(document.text(type), type)
            }

            type = document.nextNamed(type)
        }

        var section = document.child(0, "Objects")
        while section != Missing
        {
            var element = document.elements[section].firstChild
            while element != Missing
            {
                let id = document.value(element)
                if id and id.kind == .Integer
                {
                    if indices.contains(id.integer)
                    {
                        fail invalidError("FBX object identifier % is used twice", id.integer)
                    }

                    indices.add(id.integer, cast(u32, .objects.count))
                    .objects.add({kind: kindOf(document.elements[element].name),
                                  element: element,
                                  name: document.text(element, 1),
                                  class: document.text(element, 2),
                                  properties: document.propertiesOf(element),
                                  template: .templateOf(element, ref types)})
                }

                element = document.elements[element].next
            }

            section = document.nextNamed(section)
        }

        var connections: Array!{Connection}
        section = document.child(0, "Connections")
        while section != Missing
        {
            var element = document.child(section, "C")
            while element != Missing
            {
                let toProperty = document.text(element) == "OP"
                if toProperty or document.text(element) == "OO"
                {
                    let child  = indices.tryFind(document.integer(element, 1, -1))
                    let parent = indices.tryFind(document.integer(element, 2, -1))
                    if child and parent and child.value != SceneRoot
                    {
                        connections.add({child.value, parent.value, toProperty ? document.text(element, 3) : ""})
                    }
                }

                element = document.nextNamed(element)
            }

            section = document.nextNamed(section)
        }

        .link(connections)
    }

    // Indexes the connections of the objects, by parent and by child.
    mtd link(connections: Array!{Connection})
        where ends .children.links
        where ends .children.starts
        where ends .parents.links
        where ends .parents.starts
        where .children.links keeps connections.buffer
        where .parents.links keeps connections.buffer
    {
        .children.build(connections.toSlice(), .objects.count, byParent: true)
        .parents.build(connections.toSlice(), .objects.count, byParent: false)
    }

    // Returns the default properties `types`, which maps an object type to its definition, gives
    // the type of `element`.
    private mtd templateOf(element: u32, types: *const HashTable!{string, u32})->u32
    {
        let document = .document
        let section  = document.elements[element].name
        let type     = types.tryFind(section)
        if not type
        {
            return Missing
        }

        // Attributes of every class share one object type, but its template describes one class.
        let template = document.child(type.value, "PropertyTemplate")
        if section == "NodeAttribute" and
           (not Utf8.startsWith(document.text(template), "Fbx") or
            document.text(template)[3 to ] != document.text(element, 2))
        {
            return Missing
        }

        return document.propertiesOf(template)
    }
}

impl ObjectGraph
{
    // Returns the objects connected into `object`.
    mtd const childrenOf(object: u32)->[..] const Link => .linksOf(ref .children, object)

    // Returns the objects `object` is connected into.
    mtd const parentsOf(object: u32)->[..] const Link => .linksOf(ref .parents, object)

    private mtd const linksOf(table: *const LinkTable, object: u32)->[..] const Link
        => table.links.toSlice()[table.starts[object] until table.starts[object + 1]]

    // Returns the first object of `kind` connected into `object`, or `Missing`.
    mtd const childOf(object: u32, kind: ObjectKind)->u32
    {
        for link in .childrenOf(object) where .objects[link.object].kind == kind
        {
            return link.object
        }

        return Missing
    }

    // Returns the class an object states after its name, such as `Mesh` or `Cluster`.
    mtd const classOf(object: u32)->string => .objects[object].class

    // Returns element `name` of `object`, or `Missing`.
    mtd const member(object: u32, name: string)->u32 => .document.child(.objects[object].element, name)

    // Returns what the file knows `object` by, a number or a name, for error messages.
    mtd const idOf(object: u32)->String
    {
        return .document.isNamed() ? Format.toString("\"%\"", .nameOf(object)) :
               Format.toString("%", .document.integer(.objects[object].element))
    }

    // Returns the name of `object` without the class both containers attach to it: `Model::Cube`
    // in ASCII files, `Cube`, a zero, a one and `Model` in binary files.
    mtd const nameOf(object: u32)->String
    {
        var name = .objects[object].name
        if .document.ascii
        {
            let mark = Utf8.indexOf(name, "::")
            if mark != Swag.U64.Max
            {
                name = name[mark + 2 to]
            }

            var result = String.from(name)
            result.replace("&quot;", "\"")
            return validName(result)
        }

        let mark = Utf8.indexOf(name, 0_u8)
        return validName(mark == Swag.U64.Max ? name : name[until mark])
    }

    // Returns the element of property `name` that `object` states itself, or `Missing`.
    mtd const ownProperty(object: u32, name: string)->u32 => .findProperty(.objects[object].properties, name)

    // Returns the element of property `name` of `object`, its default when it states none.
    mtd const property(object: u32, name: string)->u32
    {
        let own = .ownProperty(object, name)
        return own != Missing ? own : .findProperty(.objects[object].template, name)
    }

    // Returns the element of property `name` in the list `properties`, or `Missing`.
    mtd const findProperty(properties: u32, name: string, compare = Utf8.ComparisonType.Latin1)->u32
    {
        var element = .document.firstProperty(properties)
        for _ in MaxPropertiesScanned
        {
            if element == Missing or Utf8.compare(.document.text(element), name, compare) == 0
            {
                return element
            }

            element = .document.nextNamed(element)
        }

        return Missing
    }

    mtd const realProperty(object: u32, name: string, fallback: f64)->f64
        => .document.real(.property(object, name), .document.propertyValue(), fallback)

    mtd const integerProperty(object: u32, name: string, fallback: s64)->s64
        => .document.integer(.property(object, name), .document.propertyValue(), fallback)

    mtd const textProperty(object: u32, name: string)->string
        => .document.text(.property(object, name), .document.propertyValue())

    mtd const vectorProperty(object: u32, name: string, fallback: Vector3 = {})->Vector3
        => .vectorAt(.property(object, name), fallback)

    // Returns the three numbers of property element `element`.
    mtd const vectorAt(element: u32, fallback: Vector3)->Vector3
    {
        let first  = .document.propertyValue()
        let result = Vector3{cast(f32, .document.real(element, first, fallback.x)),
                             cast(f32, .document.real(element, first + 1, fallback.y)),
                             cast(f32, .document.real(element, first + 2, fallback.z))}
        return result.isFinite() ? result : fallback
    }
}

// Keeps a name readable when an old exporter wrote it in the code page of its host.
func validName(name: string)->String
{
    var result = String.from(name)
    if not Utf8.isValid(name)
    {
        for ref c in result.toSlice() where deref c >= 0x80
        {
            deref c = '?'
        }
    }

    return result
}

// The conversion from the axes and unit of a file to Prism's: right-handed, Y up, in meters.
struct SceneSpace
{
    axes:   Matrix4x4     // Axis change, for row vectors.
    meters: f32           // Length of one unit of the file.
}

impl SceneSpace
{
    mtd const isIdentity()->bool => .meters == 1 and .axes == Matrix4x4.createIdentity()

    // Returns the axis change as a rotation, which it is when its determinant is positive.
    mtd const rotation()->Quaternion
    {
        // The images of the axes give the turn in two steps: X into place, then Y around it.
        let x     = .axes.transformDirection(Vector3.UnitX)
        let y     = .axes.transformDirection(Vector3.UnitY)
        let first = Quaternion.fromToRotation(Vector3.UnitX, x)
        let from  = first.rotate(Vector3.UnitY)
        if from.dot(y) < -0.5
        {
            // Opposite directions share no plane, and the turn is half a circle around X.
            return Quaternion.fromAxisAngle(x, Math.ConstF32.Pi).multiply(first).normalized()
        }

        return Quaternion.fromToRotation(from, y).multiply(first).normalized()
    }

    // Returns the full conversion, for row vectors.
    mtd const matrix()->Matrix4x4 => .axes.multiplied(Matrix4x4.createScale({.meters, .meters, .meters}))
}

impl SceneSpace
{
    // Reads the `GlobalSettings` section. Axes that do not form a basis keep the FBX default,
    // which is Prism's: X right, Y up and Z toward the viewer.
    func read(document: *const Document)->SceneSpace
    {
        // The settings are shaped like an object, and versions 6.x store them among the objects.
        let section  = document.child(0, document.isNamed() ? "Objects" : "GlobalSettings")
        let settings = document.propertiesOf(document.isNamed() ? document.child(section, "GlobalSettings") : section)

        func setting(document: *const Document, settings: u32, name: string, fallback: f64)->f64
        {
            var element = document.firstProperty(settings)
            while element != Missing and document.text(element) != name
            {
                element = document.nextNamed(element)
            }

            return document.real(element, document.propertyValue(), fallback)
        }

        var result: #returntype
        let centimeters = cast(f32, setting(document, settings, "UnitScaleFactor", 1))
        result.meters = centimeters > 0 and Math.isFinite(centimeters) ? centimeters / 100 : 0.01
        result.axes.setIdentity()

        let sources: [3] f64 = [setting(document, settings, "CoordAxis", 0),
                                setting(document, settings, "UpAxis", 1),
                                setting(document, settings, "FrontAxis", 2)]
        let signs: [3] f64 = [setting(document, settings, "CoordAxisSign", 1),
                              setting(document, settings, "UpAxisSign", 1),
                              setting(document, settings, "FrontAxisSign", 1)]
        var used: [3] bool
        for source in sources
        {
            if (source != 0 and source != 1 and source != 2) or used[cast(u32, source)]
            {
                return result
            }

            used[cast(u32, source)] = true
        }

        for target in 3
        {
            for source in 3
            {
                result.axes.m[source, target] = 0
            }

            result.axes.m[cast(u32, sources[target]), target] = signs[target] < 0 ? -1 : 1
        }

        return result
    }
}
