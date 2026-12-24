#global private

// Both catch paths initialize the caller return slot, including consecutive failed calls.

var drops:  u32
var target: u32 = 12
struct Owner
{
    data:     maybe *u32
    reserved: [16] u64
}
impl Owner
{
    mtd opDrop()
    {
        Swag.assert(.data == null or .data == ref target)
        if .data
        {
            drops += 1
        }
    }
}
#[Swag.NoInline]
func load(ok: bool)->Owner fail
{
    if not ok
    {
        fail 7
    }
    return {data: ref target}
}
#[Swag.NoInline]
func fallback(ok: bool)->Owner
{
    return catch load(ok) orelse Owner{}
}
#[Swag.NoInline]
func expressionFallback(ok: bool)->Owner => catch load(ok) orelse Owner{}

#[Swag.Inline]
func inlineFallback(ok: bool)->Owner => catch load(ok) orelse Owner{}

#test
{
    for index in 1000
    {
        scope
        {
            let result = fallback(index % 2 == 0)
            Swag.require(result.data == (index % 2 == 0 ? ref target : null))
            let expressionResult = expressionFallback(index % 2 == 0)
            Swag.require(expressionResult.data == result.data)
            let inlineResult = inlineFallback(index % 2 == 0)
            Swag.require(inlineResult.data == result.data)
        }
    }
    Swag.require(drops == 1500)
}
