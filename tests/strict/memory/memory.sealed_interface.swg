#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
using Core

// What implements an interface marked `Swag.SelfContained` shows nothing that a caller has. The one that holds such an interface takes it to
// show nothing that it owns, and changes its own storage.

#[Swag.SelfContained]
interface IRender
{
    mtd flush()
}

// Right: it owns what it has.
struct Screen
{
    lines: Array!{u32}
    count: u32
}

impl IRender for Screen
{
    mtd impl flush() {}
}

// Wrong: it shows the bytes of someone else.
struct Viewer
{
    #[Swag.View]
    seen: [..] const u32 = []     // swc-expected-error {{strict_err_sealed_view}}
}

impl IRender for Viewer
{
    mtd impl flush() {}
}

// Wrong: what it owns shows them.
struct Line
{
    text: string
}

struct Log
{
    lines: Array!{Line}     // swc-expected-error {{strict_err_sealed_view}}
}

impl IRender for Log
{
    mtd impl flush() {}
}

struct Painter
{
    #[Swag.View]
    itf:     maybe IRender
    cmds:    Array!{u32}
    screens: Array!{Screen}
}

// Right: the painter borrows the interface and changes its own list.
func draw(painter: *Painter)
    where ends painter
{
    painter.cmds.add(1)
    if let other = painter.itf
    {
        other.flush()
    }
}

// Wrong: the interface is one of the own screens, which the list moves.
func useOwn()
{
    var painter: Painter
    painter.screens.add({})
    painter.itf = ref painter.screens[0]
    painter.screens.add({})
    if let other = painter.itf     // swc-expected-error {{strict_err_ended_view}}
    {
        other.flush()
    }
}

// Wrong: the interface is a local that ends.
func useLocal(painter: *Painter)
{
    var screen: Screen
    painter.itf = ref screen     // swc-expected-error {{strict_err_escaping_view}}
}

// Wrong, also in the source of the type: a sealed interface never receives a view of its own holder, which another function would not see.
func link(painter: *Painter)
{
    if painter.screens.count != 0
    {
        painter.itf = ref painter.screens[0]     // swc-expected-error {{strict_err_escaping_view}}
    }
}

// Wrong: the list is beside the painter, in the object that has them both.
struct App
{
    painter: Painter
    screens: Array!{Screen}
}

func linkApp(app: *App)
{
    if app.screens.count != 0
    {
        app.painter.itf = ref app.screens[0]     // swc-expected-error {{strict_err_escaping_view}}
    }
}

// Wrong: a closure shows what it captured, and another interface what is behind it, also in a list that the object owns.
interface IOther
{
    mtd ping()
}

struct Hooks
{
    run: func||()     // swc-expected-error {{strict_err_sealed_view}}
}

impl IRender for Hooks
{
    mtd impl flush() {}
}

struct Chain
{
    others: Array!{IOther}     // swc-expected-error {{strict_err_sealed_view}}
}

impl IRender for Chain
{
    mtd impl flush() {}
}

// Wrong: a clause of a function that fills the interface does not let it show the list of its holder.
func fill(painter: *Painter, dest: IRender)
    where painter keeps dest
{
    painter.itf = dest
}

func fillWithOwn()
{
    var painter: Painter
    painter.screens.add({})
    fill(ref painter, ref painter.screens[0])
    painter.screens.add({})
    if let other = painter.itf     // swc-expected-error {{strict_err_ended_view}}
    {
        other.flush()
    }
}

// Wrong: the call ends the list that the interface of its argument shows.
func growBoth(painter: *Painter, screens: *Array!{Screen})
    where ends screens
{
    screens.add({})
    if let other = painter.itf
    {
        other.flush()
    }
}

func callBoth()
{
    var screens: Array!{Screen}
    screens.add({})
    var painter: Painter
    painter.itf = ref screens[0]
    growBoth(ref painter, ref screens)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the interface is a local.
func localInterface()
{
    var screens: Array!{Screen}
    screens.add({})
    let itf: IRender = ref screens[0]
    screens.add({})
    itf.flush()     // swc-expected-error {{strict_err_ended_view}}
}
