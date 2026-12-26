#global #[Swag.StrictSafety]
#global private
using Core

// A closure in a field without a mark shows what it captured, and the type of its object does not say so. The checker does not follow it when
// the whole object goes somewhere. So the closure captures only values where it goes in such a field, or a clause names it.

struct Item
{
    value: s32
}

struct Menu
{
    count: s32
    on:    maybe func||()
}

struct Window
{
    menu: Menu
}

func keepsAll(window: *Window, action: func||())
    where window keeps action
{
    window.menu.on = action
}

func givesLocal(window: *Window)
{
    var item = Item{5}
    keepsAll(window, func|ref item|() { discard item.value; })     // swc-expected-error {{strict_err_stored_capture}}
}

func copiesObject(window: *Window)
{
    var item = Item{5}
    var menu: Menu
    menu.on     = func|ref item|() { discard item.value; }     // swc-expected-error {{strict_err_stored_capture}}
    window.menu = menu
}

func copiesNewObject(window: *Window)
{
    var item = Item{5}
    window.menu = Menu{1, func|ref item|() { discard item.value; }}     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: what is in the field was judged where it went there.
func copiesGiven(window: *Window, menu: *Menu)
{
    window.menu = deref menu
}

// Right: it captured values.
func copiesValues(window: *Window)
{
    let count = 5
    window.menu = Menu{1, func|count|() { discard count; }}
}

func hidesReceived(window: *Window, action: func||())
{
    var menu: Menu
    menu.on = action     // swc-expected-error {{strict_err_stored_capture}}
    copiesGiven(window, ref menu)
}

func buildsReceived(window: *Window, action: func||())
{
    window.menu = Menu{1, action}     // swc-expected-error {{strict_err_stored_capture}}
}

func givesReceived(action: func||())->Menu
{
    return Menu{1, action}     // swc-expected-error {{strict_err_stored_capture}}
}

func oneOfTwo(menu: *Menu, action: func||(), isGiven: bool)
{
    let one = isGiven ? action : func||() {}
    menu.on = one     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: the clause tells the callers.
func made(action: func||())->Menu
    where result from action
{
    return Menu{1, action}
}

func givesNew()->Menu
{
    var item = Item{5}
    return made(func|ref item|() { discard item.value; })     // swc-expected-error {{strict_err_stored_capture}}
}

func callsWithObject(window: *Window)
{
    var item = Item{5}
    var menu = Menu{1, func|ref item|() { discard item.value; }}     // swc-expected-error {{strict_err_stored_capture}}
    copiesGiven(window, ref menu)
}

struct Marked
{
    #[Swag.View]
    on: maybe func||()
}

// The field that it comes from says that it shows something.
func fromAMark(menu: *Menu, marked: *Marked)
{
    menu.on = marked.on     // swc-expected-error {{strict_err_stored_capture}}
}

func throughAnAddress(menu: *Menu, item: *Item)
{
    let place = ref menu.on
    deref place = func|item|() { item.value += 1; }     // swc-expected-error {{strict_err_stored_capture}}
}

// The clause tells the callers of the marked field only.
func inBoth(menu: *Menu, marked: *Marked, action: func||())
    where marked keeps action
{
    marked.on = action
    menu.on   = action     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_stored_capture}}
}

struct Plain
{
    on: func||()
}

func puts(place: *func||(), action: func||())
    where place keeps action
{
    deref place = action
}

func byACall(plain: *Plain, item: *Item)
{
    puts(ref plain.on, func|item|() { item.value += 1; })     // swc-expected-error {{strict_err_stored_capture}}
}

struct Bar
{
    menus: [2] Menu
    all:   [2] func||()
}

func anElement(bar: *Bar, index: u32, item: *Item)
{
    bar.menus[index].on = func|item|() { item.value += 1; }     // swc-expected-error {{strict_err_stored_capture}}
}

struct Line
{
    name:   String
    values: [8] u64
    sizes:  [4] u64
}

struct Page
{
    menu:  Menu
    lines: [3] Line
}

// Right: a line has no closure, wherever it goes in an object that has one.
func aLine(page: *Page, index: u32)
{
    page.lines[index] = Line{}
    page.lines[index] = lineOf("a")
}

func lineOf(text: string)->Line
{
    return Line{name: String.from(text)}
}

struct Box!{T}
{
    value: T
}

func inAGeneric(box: *Box!{func||()}, action: func||())
{
    box.value = action     // swc-expected-error {{strict_err_stored_capture}}
}

struct Job
{
    run: Swag.MovedFunc!{func||()}
}

struct Tag
{
    text: String
    #[Swag.View]
    item: maybe *Item
}

func movedOne(job: *Job, item: *Item)
{
    var tag = Tag{String.from("a"), item}
    job.run = func|#move tag|() { discard tag.text.length; }     // swc-expected-error {{strict_err_stored_capture}}
}

func movedResult(item: *Item)->Swag.MovedFunc!{func||()}
{
    var tag = Tag{String.from("a"), item}
    return func|#move tag|() { discard tag.text.length; }     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: the closure owns the text.
func movedText(job: *Job)
{
    var text = String.from("a")
    job.run = func|#move text|() { discard text.length; }
}

// Right code that is refused: the closure and its object end with the function.
func stays()
{
    var item = Item{5}
    let menu = Menu{1, func|ref item|() { item.value += 1; }}     // swc-expected-error {{strict_err_stored_capture}}
    menu.on!()
}

// Right: the mark lets the checker follow it.
func staysMarked()
{
    var item   = Item{5}
    let marked = Marked{func|ref item|() { item.value += 1; }}
    marked.on!()
}

func nothing() {}

// Right: a closure that captures nothing, or only values, asks nothing of who gives it.
func onlyValues(window: *Window, menu: *Menu, plain: *Plain, number: u32)
{
    let text = "abc"
    puts(ref plain.on, func|number|() { discard number; })
    keepsAll(window, func||() {})
    keepsAll(window, func|text|() { discard text.count; })
    keepsAll(window, ref nothing)
    menu.on     = func|number|() { discard number; }
    window.menu = made(func|number|() { discard number; })
    window.menu = made(ref nothing)
    var local: Menu
    local.on    = func|number|() { discard number; }
    window.menu = local
}

func ofAText(menu: *Menu, name: string)
{
    menu.on = func|name|() { discard name.count; }     // swc-expected-error {{strict_err_stored_capture}}
}
