#global private

alias ReferencedFunction = func()->s32

struct ReferencedFunctionHolder
{
    callback: ReferencedFunction
}

impl ReferencedFunctionHolder
{
    mtd const atFn()->*const ReferencedFunction => ref .callback
}

func referencedFunctionTarget()->s32 => 42

#test
{
    let holder: ReferencedFunctionHolder = ReferencedFunctionHolder{callback: ref referencedFunctionTarget}
    let callback = holder.atFn()
    Swag.require((deref callback)() == 42)
}
