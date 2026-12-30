#global #[Swag.StrictSafety]
#global private
using Core

// A case of a tagged union that has a view, beside one that has a number, leaves a view there: the end of what holds the union ends
// nothing that such a place shows. One that can own what it shows still does. Two ways to read a number leave no address at all.

enum MarkKind
{
    Name
    Bytes
    Number
    Tint
}

struct Tint
{
    using parts: union
    {
        value: u32
        bytes: [4] u8
    }
}

union Mark(MarkKind)
{
    case .Name:   name:   struct{ text: string }
    case .Bytes:  bytes:  struct{ data: [..] const u8 }
    case .Number: number: struct{ x: u32 }
    case .Tint:   tint:   Tint
}

struct Command
{
    mark: Mark
}

struct Recorder
{
    commands: Array!{Command}
}

impl Recorder
{
    mtd finish()
        where ends .commands
    {
        .commands.clear()
    }
}

func recorder(target: *f64)->Recorder
    where result from target
    where never writes
{
    discard target
    return {}
}

// Right: the recorder shows nothing that its first call ended.
func twice()
{
    var target: f64
    var made = recorder(ref target)
    made.finish()
    made.finish()
}

// Right: what a view in a command shows is not in the recorder.
func textStays()
{
    var target: f64
    var made = recorder(ref target)
    let mark = ref made.commands[0].mark
    if mark is .Name
    {
        let text = mark.name.text
        made.finish()
        discard text.count
        made.finish()
    }
}

struct Palette
{
    colors: Array!{Tint}
}

impl Palette
{
    mtd finish()
        where ends .colors
    {
        .colors.clear()
    }
}

func palette(target: *f64)->Palette
    where result from target
    where never writes
{
    discard target
    return {}
}

// Right: a color has no address to end.
func colorsTwice()
{
    var target: f64
    var made = palette(ref target)
    made.finish()
    made.finish()
}

// A view of the commands themselves ends with them.
func commandsEnd()
{
    var target: f64
    var made  = recorder(ref target)
    let items = made.commands.toSlice()
    made.finish()
    discard items.count     // swc-expected-error {{strict_err_ended_view}}
}

enum CellKind
{
    Owner
    View
}

union Cell(CellKind)
{
    case .Owner: owner: struct{ text: String }
    case .View:  view:  struct{ text: string }
}

struct Entry
{
    cell: Cell
}

// One case owns a text where the other one has a view: what is there ends with the entries.
func ownedEnds(entries: *Array!{Entry})
    where ends entries
{
    let cell = ref entries[0].cell
    if cell is .Owner
    {
        let text = cell.owner.text.toString()
        entries.clear()
        discard text.count     // swc-expected-error {{strict_err_ended_view}}
    }
}
