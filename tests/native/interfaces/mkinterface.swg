#global private

interface IAction
{
    mtd accept(id: s32)->bool
    mtd execute(id: s32)->s32
}

struct UndoAction {}
struct RedoAction {}

impl IAction for UndoAction
{
    mtd impl accept(id: s32)->bool => id == 1
    mtd impl execute(id: s32)->s32 => id + 40
}

impl IAction for RedoAction
{
    mtd impl accept(id: s32)->bool => id == 2
    mtd impl execute(id: s32)->s32 => id + 80
}

func validateRuntimeInterface(itf: IAction, expectedType: *const Swag.TypeInfoStruct, expectNullObject: bool)->bool
{
    let runtimeItf = cast(*Swag.Interface, ref itf)
    if runtimeItf == null or runtimeItf.itable == null
    {
        return false
    }

    let kind      = assume cast(*const Swag.TypeInfoStruct, Swag.kindOf(itf))
    let tableType = cast(maybe *const Swag.TypeInfoStruct, deref runtimeItf.itable)
    if kind != expectedType or tableType != expectedType
    {
        return false
    }

    if expectNullObject
    {
        return runtimeItf.obj == null
    }

    return runtimeItf.obj != null and runtimeItf.obj != cast(*void, runtimeItf)
}

#test
{
    let actions: [2] IAction = [
        Swag.makeInterface(null, #typeof(UndoAction{}), IAction),
        Swag.makeInterface(null, #typeof(RedoAction{}), IAction)
        ]

    Swag.require(actions[0].accept(1))
    Swag.require(actions[1].execute(3) == 83)
    Swag.require(validateRuntimeInterface(actions[0], cast(*const Swag.TypeInfoStruct, #typeof(UndoAction{})), true))
    Swag.require(validateRuntimeInterface(actions[1], cast(*const Swag.TypeInfoStruct, #typeof(RedoAction{})), true))

    var local = UndoAction{}
    var castAction: IAction = local
    Swag.require(validateRuntimeInterface(castAction, cast(*const Swag.TypeInfoStruct, #typeof(UndoAction{})), false))

    let constPtr: *const UndoAction = ref local
    let constAction = Swag.makeInterface(constPtr, UndoAction, IAction)
    let rawConst    = cast(maybe *const UndoAction, constAction.buffer)
    #assert(#typeof(constAction) == const IAction)
    Swag.require(rawConst == constPtr)

    let constFromDeref: const IAction = deref constPtr
    let rawFromDeref = cast(maybe *const UndoAction, constFromDeref.buffer)
    #assert(#typeof(constFromDeref) == const IAction)
    Swag.require(rawFromDeref != null)

    let constRef: *const UndoAction = ref local
    let constFromRef = Swag.makeInterface(constRef, UndoAction, IAction)
    let rawFromRef   = cast(maybe *const UndoAction, constFromRef.buffer)
    #assert(#typeof(constFromRef) == const IAction)
    Swag.require(rawFromRef == constPtr)

    let boxedConstAction   = Swag.makeAny(ref constAction, const IAction)
    let unboxedConstAction = assume cast(const IAction, boxedConstAction)
    let rawUnboxedConst    = cast(maybe *const UndoAction, unboxedConstAction.buffer)
    #assert(#typeof(unboxedConstAction) == const IAction)
    Swag.require(rawUnboxedConst == constPtr)

    let constFromValue: const IAction = local
    #assert(#typeof(constFromValue) == const IAction)
}
