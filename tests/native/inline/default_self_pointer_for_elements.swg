#global private

struct InlineDefaultSelfCell
{
    value: s32
}

struct InlineDefaultSelfCells
{
    values: [1] InlineDefaultSelfCell
}

impl InlineDefaultSelfCells
{
    #[Swag.Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {

        #static if ptr
        {
            #inject(stmt, item = cast(*InlineDefaultSelfCell, ref (me.values[0])), index = 0_u64)
        }
        else
        {
            #inject(stmt, item = me.values[0], index = 0_u64)
        }
    }
}

var InlineDefaultSelfItems: InlineDefaultSelfCells

#[Swag.Inline]
func inlineDefaultSelfPtr(x, y: s32, self: maybe *InlineDefaultSelfCell = null)->bool
{
    for ref c in InlineDefaultSelfItems
    {
        if c == self
        {
            return false
        }
        if c.value == x + y
        {
            return true
        }
    }

    return false
}

#test
{
    Swag.require(inlineDefaultSelfPtr(0, 0))
}
