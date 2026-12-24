#global #[Swag.StrictSafety]
#global private
using Core

// Right: a list of views shows what its elements show, so the result can be one, with its clause or without it.

struct Shape
{
    #[Swag.View]
    name: string
    size: u32
}

struct Item
{
    name: String
    size: u32
}

public func listOf(text: string)->Array!{string}
{
    var result: Array!{string}
    result.add(text)
    return result
}

public func listSaid(text: string)->Array!{string}
    where result from text
{
    var result: Array!{string}
    result.add(text)
    return result
}

public func shapesOf(all: [..] Item)->Array!{Shape}
{
    var result: Array!{Shape}
    for ref item in all
    {
        result.add(Shape{item.name.toString(), item.size})
    }

    return result
}

public func listOfTheOther(left, right: string)->Array!{string}
    where result from left
{
    discard left
    var result: Array!{string}
    result.add(right)     // swc-expected-error {{strict_err_wrong_result}}
    return result
}

public func firstOf(texts: string...)->string => texts[0]

func readAfter()
{
    var name = String.from("a")
    let all  = listSaid(name.toString())
    name.clear()
    discard all[0].count     // swc-expected-error {{strict_err_ended_view}}
}
