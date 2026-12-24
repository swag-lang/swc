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

func callReferencedFunction()->s32
{
    let holder: ReferencedFunctionHolder = ReferencedFunctionHolder{callback: ref referencedFunctionTarget}
    let callback = holder.atFn()
    return (deref callback)()
}

#test
{
    const result = #run callReferencedFunction()
    #assert(result == 42)
}
