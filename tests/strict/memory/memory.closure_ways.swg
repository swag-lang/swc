#global #[Swag.StrictSafety]
#global private
using Core

// The ways that a closure takes to a field without a mark, and what stays right.

struct Item
{
    value: s32
}

struct Tag
{
    text: String
    #[Swag.View]
    item: maybe *Item
}

struct Menu
{
    count: s32
    on:    maybe func||()
}

struct Window
{
    all: Array!{Menu}
}

struct Job
{
    run: Swag.MovedFunc!{func||()}
}

struct Two
{
    all: [2] maybe func||()
}

func ofAList(menu: *Menu, item: *Item, index: u32)
{
    let all: [2] func||() = [func|item|() { item.value = 1; }, func||() {}]     // swc-expected-error {{strict_err_stored_capture}}
    menu.on = all[index]
}

func ofValues(menu: *Menu, number: s32, index: u32)
{
    let all: [2] func||() = [func|number|() { discard number; }, func||() {}]
    menu.on = all[index]
}

func givesOne(number: s32)->func||()
{
    return func|number|() { discard number; }
}

func ofAResult(menu: *Menu)
{
    menu.on = givesOne(5)
}

func ofAField(menu: *Menu, item: *Item)
{
    var local: Menu
    local.on = func|item|() { item.value = 1; }     // swc-expected-error {{strict_err_stored_capture}}
    menu.on  = local.on
}

func ofAnElement(menu: *Menu, item: *Item)
{
    var local: Two
    local.all[0] = func|item|() { item.value = 1; }     // swc-expected-error {{strict_err_stored_capture}}
    menu.on      = local.all[0]
}

func ofTheElements(two: *Two, item: *Item)
{
    var local: [2] maybe func||()
    local[0] = func|item|() { item.value = 1; }     // swc-expected-error {{strict_err_stored_capture}}
    two.all  = local
}

func ofAChoice(menu: *Menu, item: *Item, isGiven: bool)
{
    var local: Menu
    local.on = func|item|() { item.value = 1; }     // swc-expected-error {{strict_err_stored_capture}}
    menu.on  = isGiven ? local.on : null
}

func insideAnother(menu: *Menu, item: *Item)
{
    let one = func|item|() { item.value = 1; }     // swc-expected-error {{strict_err_stored_capture}}
    menu.on = func|const one|() { one(); }         // swc-expected-error {{strict_err_escaping_view}}
}

func inTheResult(item: *Item)->Two
{
    return Two{[func|item|() { item.value = 1; }, null]}     // swc-expected-error {{strict_err_stored_capture}}
}

func takesMoved(job: *Job, action: #move Swag.MovedFunc!{func||()})
{
    job.run = #move action     // swc-expected-error {{strict_err_stored_capture}}
}

func givesMoved(item: *Item)->Job
{
    var tag = Tag{String.from("a"), item}
    return Job{func|#move tag|() { discard tag.text.length; }}     // swc-expected-error {{strict_err_stored_capture}}
}

func addsMoved(jobs: *Array!{Job}, item: *Item)
{
    var tag = Tag{String.from("a"), item}
    jobs.add(Job{func|#move tag|() { discard tag.text.length; }})     // swc-expected-error {{strict_err_stored_capture}}
}

func addsBare(all: *Array!{Swag.MovedFunc!{func||()}}, item: *Item)
{
    var tag = Tag{String.from("a"), item}
    all.add(func|#move tag|() { discard tag.text.length; })     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: the closure ends with the function.
func runsMoved(item: *Item)
{
    var tag = Tag{String.from("a"), item}
    let run = func|#move tag|() { discard tag.text.length; }
    run()
}

// The clause names the list, whose items do not say that they show something.
func addsBehind(all: *Array!{Menu}, action: func||())
    where all keeps action
{
    all.add(Menu{1, action})     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_stored_capture}}
}

func callsBehind(all: *Array!{Menu}, item: *Item)
{
    addsBehind(all, func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
}

func ofALocalList(window: *Window, item: *Item)
{
    var all: Array!{Menu}
    addsBehind(ref all, func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
    window.all = #move all
}

func givesTheList(item: *Item)->Array!{Menu}
{
    var all: Array!{Menu}
    addsBehind(ref all, func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
    return all
}

struct Slot
{
    all: Array!{func||()}
}

struct Room
{
    slot: Slot
    bare: Array!{func||()}
}

func addsToAList(room: *Room, item: *Item)
{
    room.bare.add(func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
}

func movesAList(room: *Room, item: *Item)
{
    var local: Array!{func||()}
    local.add(func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
    room.bare = #move local
}

func movesAnObject(room: *Room, item: *Item)
{
    var local: Slot
    local.all.add(func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
    room.slot = #move local
}

func givesAnObject(item: *Item)->Slot
{
    var local: Slot
    local.all.add(func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
    return local
}

// Right: the list ends with the function.
func keepsAList(item: *Item)
{
    var local: Slot
    local.all.add(func|item|() { item.value = 1; })
    for call in local.all
    {
        call()
    }
}

struct Shelf
{
    #[Swag.View]
    menus: [2] maybe *Menu
}

func onAShelf(shelf: *Shelf, action: func||())
    where shelf keeps action
{
    let menu = shelf.menus[0]
    if menu
    {
        menu.on = action     // swc-expected-error {{strict_err_missing_clause}} {{strict_err_stored_capture}}
    }
}

func ofALocalShelf(menu: *Menu, item: *Item)
{
    var shelf = Shelf{[menu, null]}
    onAShelf(ref shelf, func|item|() { item.value = 1; })     // swc-expected-error {{strict_err_stored_capture}}
}

alias Moved = Swag.MovedFunc!{func||()}

func putsMoved(place: *Moved, action: #move Moved)
{
    deref place = #move action     // swc-expected-error {{strict_err_stored_capture}}
}

func putsItsOwn(place: *Moved, item: *Item)
{
    var tag = Tag{String.from("a"), item}
    deref place = func|#move tag|() { discard tag.text.length; }     // swc-expected-error {{strict_err_stored_capture}}
}

func passesMoved(action: #move Moved)->Moved
{
    return #move action     // swc-expected-error {{strict_err_stored_capture}}
}

func passesNamed(action: #move Moved)->Moved
    where result from action
{
    return #move action
}

func passesItsOwn(item: *Item)->Moved
{
    var tag = Tag{String.from("a"), item}
    return passesNamed(func|#move tag|() { discard tag.text.length; })     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: the closure has a text, and nothing that ends before it.
func passesAText(place: *Moved)
{
    var text = String.from("a")
    deref place = passesNamed(func|#move text|() { discard text.length; })
}
