#global private

struct A
{
    count: s32
    x:     s32
    y:     s32
}

impl A
{
    mtd const whereFunction(n: s32)->bool => .count == n

    mtd foo()
    {
        let a = .x
        #assert(#typeof(a) == s32)
        let b = .x + .y
        discard b
    }
}

func semaTest001()
{
    let value = A{count: 3, x: 1, y: 2}
    let ok    = value.whereFunction(3)
    #assert(#typeof(ok) == bool)
}

interface I {}

impl I for A
{
    mtd bar()
    {
        let a = .x
        #assert(#typeof(a) == s32)
        let b = .x + .y
        discard b
    }
}

struct AutoScopeUnaryBox!{T}
{
    value: T
}

impl AutoScopeUnaryBox
{
    func opUnary!{op: Swag.Operator}(const me)->AutoScopeUnaryBox!{T}
        where op == .BitNot
    {
        return {value: ~.value}
    }
}

func semaTest002()
{
    var value: AutoScopeUnaryBox!{s32} = {value: 42}
    let inverted = ~value
    #assert(#typeof(inverted) == AutoScopeUnaryBox!{s32})
    #assert(#typeof(inverted.value) == s32)
}
