#global #[Swag.StrictSafety]
#global private
using Core

// Defects of this repository that read memory after its release, reduced to what was wrong.

struct TypeValue
{
    #[Swag.View]
    name: string
}

struct Grid
{
    items: Array!{TypeValue}
}

// The rows of the property grid of Swag Capture kept a view of a parameter that is passed by value.
func addRow(grid: *Grid, name: String)
{
    grid.items.add(TypeValue{name.toString()})     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the view that the caller gives outlives the grid.
func addRowOfText(grid: *Grid, name: string)
{
    grid.items.add(TypeValue{name})
}

func fileName(path: string)->String => String.from(path)

// Swag Scope kept a view of a value that ended with its statement.
func lexerOf(path: string)->u64
{
    let baseName = fileName(path).toString()
    return baseName.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right.
func lexerOfOwner(path: string)->u64
{
    let baseName = fileName(path)
    return baseName.toString().count
}

// Right: the value lives until the end of the statement that uses its view.
func lengthOf(path: string)->u64 => fileName(path).toString().count

struct Scene
{
    meshes: Array!{u32}
}

func load(count: u64)->Scene
{
    var scene: Scene
    scene.meshes.resize(count)
    return scene
}

// The tests of Prism read an element of a scene that nothing held.
func firstMesh()->u32
{
    let mesh = ref load(1).meshes[0]
    return deref mesh     // swc-expected-error {{strict_err_ended_view}}
}

struct Refusal
{
    using base: Swag.BaseError
}

// The message of a refused shortcut was a view of a text that ended when the error left.
func registers(key: string) fail
{
    let message = fileName(key)
    fail Refusal{Swag.BaseError{message.toString()}}     // swc-expected-error {{strict_err_escaping_view}}
}

struct Record
{
    #[Swag.View]
    name: string
}

// The reader of 'TagBin2' kept views of texts whose list then grew.
func readRecords(names: [..] const string)->u64
{
    var owners:  Array!{String}
    var records: Array!{Record}
    for name in names
    {
        owners.add(String.from(name))
        records.add(Record{owners[owners.count - 1].toString()})
    }

    return records.count ? records[0].name.count : 0     // swc-expected-error@-4..+0 {{strict_err_ended_view}}
}
