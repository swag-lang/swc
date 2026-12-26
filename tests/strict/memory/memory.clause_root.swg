#global #[Swag.StrictSafety]
#global private
using Core

// A clause that names a parameter says nothing of another one that the same variable can show.

struct Two
{
    public one: String
    two:        String
}

struct Node
{
    value: String
    #[Swag.View]
    next: maybe *Node
}

public func endsOther(left, right: *String)
    where ends left
{
    var one = left
    if left.length == 0
    {
        one = right
    }

    one.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the clauses name both.
public func endsBoth(left, right: *String)
    where ends left
    where ends right
{
    var one = left
    if left.length == 0
    {
        one = right
    }

    one.clear()
}

public func endsFieldOther(left, right: *Two)
    where ends left.one
{
    var one = left
    if left.one.length == 0
    {
        one = right
    }

    one.one.clear()     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the parameter itself never changes, whatever a variable that starts with it shows next.
public func returnsTheFirst(left, right: string)->string
    where result from left
{
    var text = left
    text = right
    discard text.count
    return left
}

struct Link
{
    #[Swag.View]
    next: maybe *Two
    own:  String
}

func endsNext(link: *Link)
    where ends link.next
{
    if let next = link.next
    {
        next.one.clear()
    }
}

// What is behind a field is not the parameter that has it.
public func throughTheCall(link: *Link)
    where ends link.own
{
    endsNext(link)     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the clause names it.
public func throughTheCallSaid(link: *Link)
    where ends link.next
{
    endsNext(link)
}

struct HiddenTwo
{
    one: String
}

// Right: nothing shows the text of the other one either.
public func endsHiddenOther(left, right: *HiddenTwo, isRight: bool)
{
    var one = left
    if isRight
    {
        one = right
    }

    one.one.clear()
}

public func endsHiddenWhileHeld(left, right: *HiddenTwo, isRight: bool)
{
    let text = right.one.toString()
    endsHiddenOther(left, right, isRight)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
