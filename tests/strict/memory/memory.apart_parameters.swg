#global #[Swag.StrictSafety]
#global private
using Core

// Two parameters are apart in the body: each caller shows that what the call ends is not reached by another argument.

struct Window
{
    items: Array!{u32}
    text:  String
}

// Right: the question is for the callers.
func twoParameters(a, b: *Window)
    where ends a.text
{
    let text = b.text.toString()
    a.text.clear()
    discard text.count
}

func givesOneTwice()
{
    var window = Window{}
    twoParameters(ref window, ref window)     // swc-expected-error {{strict_err_shared_argument}}
}

// The two numbers can be the same.
func givesTwoElements(windows: [..] Window, i, j: u64)
    where ends windows
{
    twoParameters(ref windows[i], ref windows[j])     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: two elements that are not the same.
func givesTheFirstTwo(windows: [..] Window)
    where ends windows
{
    twoParameters(ref windows[0], ref windows[1])
}

// Right: two variables.
func givesTwo()
{
    var one, two = Window{}
    twoParameters(ref one, ref two)
}

func byAClosure()
{
    var window = Window{}
    var count  = 0_u32
    let change = func|ref count|(a, b: *Window)
    {
        twoParameters(a, b)
        count += #wrap 1
    }

    change(ref window, ref window)     // swc-expected-error {{strict_err_shared_argument}}
}

func byAFunction()
{
    var window = Window{}
    let change = func(a, b: *Window) { twoParameters(a, b); }
    change(ref window, ref window)     // swc-expected-error {{strict_err_shared_argument}}
}

interface IChange
{
    mtd change(a, b: *Window)
        where ends a.text;
}

struct Changer
{
    count: u32
}

impl IChange for Changer
{
    mtd impl change(a, b: *Window)
        where ends a.text
    {
        let text = b.text.toString()
        a.text.clear()
        discard text.count
    }
}

func byAnInterface(shown: IChange)
{
    var window = Window{}
    shown.change(ref window, ref window)     // swc-expected-error {{strict_err_shared_argument}}
}

func byAnInterfaceOfALocal()
{
    var window  = Window{}
    var changer = Changer{}
    let shown   = cast(IChange, ref changer)
    shown.change(ref window, ref window)     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: two variables, by each way.
func apartByEachWay(shown: IChange)
{
    var one, two = Window{}
    var count    = 0_u32
    let first    = func(a, b: *Window) { twoParameters(a, b); }
    let second   = func|ref count|(a, b: *Window)
    {
        twoParameters(a, b)
        count += #wrap 1
    }

    first(ref one, ref two)
    second(ref one, ref two)
    shown.change(ref one, ref two)
}

// Two parameters are apart for the calls of the body too.
func copyOver(target: *Array!{u32}, source: *const Array!{u32})
    where ends target.buffer
{
    target.clear()
    for i in source.count
    {
        target.add(source[i])
    }
}

// Right: the callers show it.
func givesTwoPointers(left, right: *Array!{u32})
    where ends left.buffer
{
    copyOver(left, right)
}

func givesOneTwice(list: *Array!{u32})
    where ends list.buffer
{
    copyOver(list, list)     // swc-expected-error {{strict_err_shared_argument}}
}

func throughAnother()
{
    var list: Array!{u32}
    givesTwoPointers(ref list, ref list)     // swc-expected-error {{strict_err_shared_argument}}
}
