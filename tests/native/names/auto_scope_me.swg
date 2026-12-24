#global private

struct Counter
{
    count: s32
}

#[Swag.EnumFlags]
enum AutoScopeAttributes
{
    Zero = 0
    Directory
}

struct AutoScopeFileInfo
{
    attributes = AutoScopeAttributes.Zero
}

func has!{T}(flags, value: T)->bool
{
    return (flags & value) != cast(T, 0)
}

impl Counter
{
    mtd const whereFunction(n: s32)->bool => .count == n
}

impl AutoScopeFileInfo
{
    mtd const isDirectory()->bool => .attributes.has(.Directory)
}

#test
{
    let counter = Counter{count: 4}
    Swag.require(counter.whereFunction(4))
    Swag.require(not counter.whereFunction(3))

    let info = AutoScopeFileInfo{attributes: AutoScopeAttributes.Directory}
    Swag.require(info.isDirectory())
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

#test
{
    var value: AutoScopeUnaryBox!{s32} = {value: 42}
    let inverted = ~value
    Swag.require(inverted.value == -43)
}
