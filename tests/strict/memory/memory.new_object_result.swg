#global #[Swag.StrictSafety]
#global public
using Core

// A new object that shows a parameter is said by 'result keeps': 'result from' is for a result that is a part of the parameter.

struct Node
{
    #[Swag.View]
    up: maybe *Node
}

func makeKept(parent: *Node)->*Node
    where result keeps parent
{
    let node = Memory.new!{Node}()
    node.up = parent
    return node
}

func makeUnsaid(parent: *Node)->*Node
{
    let node = Memory.new!{Node}()
    node.up = parent
    return node     // swc-expected-error {{strict_err_wrong_result}}
}

func makeFrom(parent: *Node)->*Node
    where result from parent
{
    let node = Memory.new!{Node}()
    node.up = parent
    return node     // swc-expected-error {{strict_err_wrong_result}}
}
