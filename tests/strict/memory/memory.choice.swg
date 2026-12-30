#global #[Swag.StrictSafety]
#global private
using Core

// The result of a choice is in one variable, whose address each arm takes: it shows what the arms show, and is no view of itself.

struct Shown
{
    #[Swag.View]
    text: string = ""
    size: u64
}

func shownOf(name: string)->Shown
    where result from name
{
    return {name, 1}
}

func oneOfTwo(name: string, flag: bool)->Shown
    where result from name
{
    let found = shownOf(name)
    return flag ? found : {}
}

func oneOfThree(first, second: string, flag: bool)->Shown
    where result from first or second
{
    let found = shownOf(first)
    return flag ? found : first.count > 1 ? shownOf(second) : {}
}

// The size has nothing of the text.
func countOf(flag: bool)->u64
{
    var name  = String.from("a")
    let found = flag ? shownOf(name.toString()) : {}
    let size  = found.size
    name.clear()
    return size
}

func ofVariable(name: string, flag: bool)->Shown
    where result from name
{
    let own = String.from("a")
    return flag ? shownOf(own.toString()) : shownOf(name)     // swc-expected-error {{strict_err_escaping_view}}
}

// A call that writes the result directly still carries its view.
func fromLocal()->Shown
{
    let own = String.from("a")
    return shownOf(own.toString())     // swc-expected-error {{strict_err_escaping_view}}
}

func ofOther(first, second: string, flag: bool)->Shown
    where result from first
{
    return flag ? shownOf(first) : shownOf(second)     // swc-expected-error {{strict_err_wrong_result}}
}

func afterClear(flag: bool)->u64
{
    var name  = String.from("a")
    let found = flag ? shownOf(name.toString()) : {}
    name.clear()
    return found.text.count + found.text[0]     // swc-expected-error {{strict_err_ended_view}}
}
