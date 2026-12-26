#global #[Swag.StrictSafety]
#global private
using Core

// A closure that stays after its function captures only values, constants and what it owns: nobody who runs it knows what else it
// shows.

struct Window
{
    value:   s32
    onPress: maybe func||()
}

struct Button
{
    using wnd: Window
    count:     s32
}

#[Swag.EndsGroup]
func closed()
    where ends any Window {}

struct Item
{
    value: s32
    name:  string
}

struct Pair
{
    number: s32
    #[Swag.View]
    item: *Item
}

// Right: values.
func number(window: *Window, count: s32)
{
    window.onPress = func|count|() { discard count; }
}

// A group says when a window ends, and not that the place which keeps the closure ends with it: see 'theWindowIsGone'.
func grouped(window, other: *Window, button: *Button)
    where window keeps other
    where window keeps button
{
    window.onPress = func|other|() { other.value += 1; }       // swc-expected-error {{strict_err_stored_capture}}
    window.onPress = func|button|() { button.count += 1; }     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: this closure ends with the function.
func local(item: *Item)
{
    let action = func|item|() { item.value += 1; }
    action()
}

// Right: a text that never ends.
func constant(window: *Window)
{
    let name = "fixed"
    window.onPress = func|name|() { discard name.count; }
}

func pointer(window: *Window, item: *Item)
    where window keeps item
{
    window.onPress = func|item|() { item.value += 1; }     // swc-expected-error {{strict_err_stored_capture}}
}

// Another one of the same closure is right.
func second(window, other: *Window, item: *Item)
    where window keeps other
    where window keeps item
{
    window.onPress = func|other, item|() { other.value = item.value; }     // swc-expected-error {{strict_err_stored_capture}}
}

func text(window: *Window, name: string)
    where window keeps name
{
    window.onPress = func|name|() { discard name.count; }     // swc-expected-error {{strict_err_stored_capture}}
}

func list(window: *Window, values: [..] const s32)
    where window keeps values
{
    window.onPress = func|values|() { discard values.count; }     // swc-expected-error {{strict_err_stored_capture}}
}

func insideAValue(window: *Window, pair: Pair)
    where window keeps pair
{
    window.onPress = func|pair|() { discard pair.number; }     // swc-expected-error {{strict_err_stored_capture}}
}

func part(window: *Window, button: *Button)
    where window keeps button
{
    let count: *s32 = ref button.count
    window.onPress = func|count|() { deref count += 1; }     // swc-expected-error {{strict_err_stored_capture}}
}

// Who gets the closure can put it anywhere.
func made(item: *Item)->func||()
    where result from item
{
    return func|item|() { item.value += 1; }     // swc-expected-error {{strict_err_stored_capture}}
}

// The same, through a variable.
func through(window: *Window, item: *Item)
    where window keeps item
{
    let action = func|item|() { item.value += 1; }     // swc-expected-error {{strict_err_stored_capture}}
    window.onPress = action
}

// Only one of the two stays.
func oneOfTwo(window: *Window, item: *Item, count: s32)
{
    let first  = func|item|() { item.value += 1; }
    let second = func|count|() { discard count; }
    first()
    window.onPress = second
}

func eitherOne(window: *Window, item: *Item, isFirst: bool)
    where window keeps item
{
    let first  = func|item|() { item.value += 1; }     // swc-expected-error {{strict_err_stored_capture}}
    let second = func||() {}
    window.onPress = isFirst ? first : second
}

// Right: the caller judges the closure that it gives.
func received(window: *Window, action: func||())
    where window keeps action
{
    window.onPress = action
}

// What another call gave, or a variable that can have it.
func fromACall(window: *Window, item: *Item)
    where window keeps item.name
{
    let name = nameOf(item)
    window.onPress = func|name|() { discard name.count; }     // swc-expected-error {{strict_err_stored_capture}}
}

func nameOf(item: *Item)->string
    where result from item => item.name

func perhaps(window: *Window, item: *Item, isNamed: bool)
    where window keeps item.name
{
    var name = "fixed"
    if isNamed
    {
        name = nameOf(item)
    }

    window.onPress = func|name|() { discard name.count; }     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: each text that it can be is a constant.
func ownOne(window: *Window, isNamed: bool)
{
    var item = Item{1, "own"}
    var name = "fixed"
    if isNamed
    {
        name = nameOf(ref item)
    }

    window.onPress = func|name|() { discard name.count; }
}

// The function that this one calls keeps it.
func givesToACall(window: *Window, item: *Item)
    where window keeps item
{
    received(window, func|item|() { item.value += 1; })     // swc-expected-error {{strict_err_stored_capture}}
}

// Right: the call ends before the item.
func givesForACall(item: *Item)
{
    runs(func|item|() { item.value += 1; })
}

func runs(action: func||())
{
    action()
}

struct Once
{
    action: Swag.MovedFunc!{func||()}
}

// Right: a text that the closure owns.
func ownedText(once: *Once, name: string)
{
    var copy = String.from(name)
    once.action = func|#move copy|() { discard copy.toString().count; }
}

struct App
{
    #[Swag.Owns]
    window: maybe *Window
}

impl App
{
    mtd opDrop()
        where ends .window
        where drops Window
    {
        Memory.delete(.window)
    }
}

struct Bell
{
    onRing: maybe func||()
}

func hang(bell: *Bell, window: *Window)
    where bell keeps window
{
    bell.onRing = func|window|() { window.value += 1; }     // swc-expected-error {{strict_err_stored_capture}}
}

func close(app: *App)
    where ends closed
{
    if app.window
    {
        Memory.delete(app.window)
        app.window = null
    }
}

func ring(bell: *Bell)
{
    let action = bell.onRing
    if action
    {
        action()
    }
}

// The bell outlives the window, and calls it. Each line is right alone: only 'hang' can refuse this.
func theWindowIsGone(app: *App)
    where ends closed
{
    var bell: Bell
    if app.window
    {
        hang(ref bell, app.window)
    }

    close(app)
    ring(ref bell)
}
