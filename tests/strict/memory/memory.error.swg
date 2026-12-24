#global #[Swag.StrictSafety]
#global private
using Core

// An error shows all the views that the failing call received, unless its type owns what it says.

struct ParseError
{
    using base: Swag.BaseError
    #[Swag.View]
    text: string
}

struct OwnedError
{
    using base: Swag.BaseError
    text:       String
}

func parse(text: string)->u64 fail
{
    if text.count == 0
    {
        fail ParseError{base: Swag.BaseError{"empty"}, text: text}
    }

    return text.count
}

func parseOwned(text: string)->u64 fail
{
    if text.count == 0
    {
        fail OwnedError{base: Swag.BaseError{"empty"}, text: String.from(text)}
    }

    return text.count
}

func leavesWithALocal()->u64 fail
{
    let name = String.from("a")
    return try parse(name.toString())     // swc-expected-error {{strict_err_escaping_view}}
}

func failsWithALocal() fail
{
    let name = String.from("a")
    fail ParseError{base: Swag.BaseError{"wrong"}, text: name.toString()}     // swc-expected-error {{strict_err_escaping_view}}
}

func readAfterItsText()
{
    var name = String.from("")
    discard catch parse(name.toString()) as e
    {
        name.clear()
        discard (assume cast(ParseError, e)).text.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Right: the error shows what the caller gave.
func passesOn(text: string)->u64 fail
{
    return try parse(text)
}

// Right: the error does not leave.
func handled()->u64
{
    let name = String.from("a")
    return catch parse(name.toString()) orelse 0
}

// Right.
func readBefore()
{
    var name = String.from("")
    discard catch parse(name.toString()) as e
    {
        discard (assume cast(ParseError, e)).text.count
        name.clear()
    }
}
