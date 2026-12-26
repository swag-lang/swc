#global #[Swag.StrictSafety]
#global private
using Core

// An object that the function makes can carry a view from one part of a parameter to another. `keeps` with the parameter itself tells that a field
// can show anything that this parameter leads to.

struct Item
{
    value: s32
    name:  String
}

struct Far
{
    #[Swag.View]
    item: maybe *Item
}

struct Ways
{
    #[Swag.View]
    far: maybe *Far
    #[Swag.View]
    near: maybe *Item
}

struct Timer
{
    count: u64
}

struct App
{
    timers: Array!{Timer}
}

struct Win
{
    #[Swag.View]
    app: maybe *App
    #[Swag.View]
    timer: maybe *Timer
    #[Swag.View]
    other: maybe *Timer
}

func wraps(ways: *Ways)
{
    let far = Memory.new!{Far}()
    far.item = ways.near
    ways.far = far
}

// Wrong: the new object shows the item that ends.
func readsMade()->s32
{
    var ways: Ways
    if true
    {
        var item: Item
        ways.near = ref item
        wraps(ref ways)
        ways.near = null
    }

    let far  = ways.far
    let last = far ? far.item : null     // swc-expected-error {{strict_err_ended_view}}
    return last ? last.value : 0
}

// Wrong: the signature does not tell it.
internal func wrapsUnsaid(ways: *Ways)
{
    let far = Memory.new!{Far}()
    far.item = ways.near
    ways.far = far     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: 'win' leads to the timers.
internal func takes(win: *Win)
    where win.timer keeps win
{
    let app = win.app
    if app and not app.timers.isEmpty()
    {
        win.timer = ref app.timers[0]
    }
}

// Wrong: the clause is about another field.
internal func takesOther(win: *Win)
    where win.timer keeps win
{
    let app = win.app
    if app and not app.timers.isEmpty()
    {
        win.other = ref app.timers[0]     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: nothing tells it.
internal func takesUnsaid(win: *Win)
{
    let app = win.app
    if app and not app.timers.isEmpty()
    {
        win.timer = ref app.timers[0]     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// Wrong: the timer was in the list that is cleared.
func readsTimer(app: *App)->u64
    where ends app.timers
{
    var win = Win{app: app}
    takes(ref win)
    app.timers.clear()
    let timer = win.timer     // swc-expected-error {{strict_err_ended_view}}
    return timer ? timer.count : 0
}

// Right: the clause says nothing about this field.
func readsOtherTimer(app: *App)->u64
    where ends app.timers
{
    var win = Win{app: app}
    takes(ref win)
    app.timers.clear()
    let timer = win.other
    return timer ? timer.count : 0
}

// Strict code of the module calls these functions. Nobody would know what is behind these fields otherwise, and no clause would be missing.
func asks(ways: *Ways, win: *Win)
{
    wrapsUnsaid(ways)
    takesOther(win)
    takesUnsaid(win)
}
