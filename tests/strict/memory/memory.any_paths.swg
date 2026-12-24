#global #[Swag.StrictSafety]
#global private
using Core

// What an 'any' shows is followed through a field, a test of its type, the arguments of a call and a result.

func inALoop()
{
    var values: [2] any = [0, 0]
    for i in 2
    {
        let n = i * 3
        values[i] = n
    }

    discard assume cast(u64, values[0])     // swc-expected-error {{strict_err_ended_view}}
}

func ofALet(count: u64)
{
    var value: any = 0
    scope
    {
        let n = count * 3
        value = n
    }

    discard assume cast(u64, value)     // swc-expected-error {{strict_err_ended_view}}
}

func ofAPointer()
{
    var value: any = 0
    scope
    {
        var name = String.from("a")
        value = ref name
    }

    discard assume cast(*String, value)     // swc-expected-error {{strict_err_ended_view}}
}

struct Named
{
    #[Swag.View]
    value: any
}

func inAField()->Named
{
    var name = String.from("a")
    return Named{ref name}     // swc-expected-error {{strict_err_escaping_view}}
}

func tested()
{
    var name       = String.from("a")
    let value: any = name.toString()
    name.clear()
    if value is string as text
    {
        discard (deref text).count     // swc-expected-error {{strict_err_ended_view}}
    }
}

func testedBefore()
{
    var name       = String.from("a")
    let value: any = name.toString()
    if value is string as text
    {
        name.clear()
        discard (deref text).count     // swc-expected-error {{strict_err_ended_view}}
    }
}

public func ofAParameter(value: any)->string => assume cast(string, value)

public func ofTheOther(value: any, name: string)->string
    where result from name
{
    discard name
    return assume cast(string, value)     // swc-expected-error {{strict_err_wrong_result}}
}

func through()
{
    var name = String.from("a")
    let text = ofAParameter(name.toString())
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func manyOf(values: ...)->string
{
    var result: string = ""
    for value in values
    {
        if value is string as text
        {
            result = deref text
        }
    }

    return result
}

func many()
{
    var name = String.from("a")
    let text = manyOf(1, name.toString())
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func forwards(values: ...)->string => manyOf(values)

func forwarded()
{
    var name = String.from("a")
    let text = forwards(1, name.toString())
    name.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
