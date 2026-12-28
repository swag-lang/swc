#global private

struct JitWithVarPoint
{
    x: s32
    y: s32
}

enum JitWithDockStyle
{
    None
    Center
}

struct JitWithDockBase
{
    dockStyle: JitWithDockStyle
}

struct JitWithDockWidget
{
    using base: JitWithDockBase
    value:      s32
}

struct JitWithDockOwner
{
    using base: JitWithDockBase
    widgetPtr:  maybe *JitWithDockWidget
}

func jitWithVarMakePoint(x, y: s32)->JitWithVarPoint
{
    var result: JitWithVarPoint
    result.x = x
    result.y = y
    return result
}

func jitWithAnonymous()->s32
{
    with var pair: struct { a, b: s32 }
    {
        .a = 8
        .b = 13
    }

    return pair.a * 100 + pair.b
}

func jitWithRetval()->struct { a, b: s32 }
{
    with var result: #returntype
    {
        .a = 21
        .b = 34
    }

    return result
}

func jitWithLocalInit()->s32
{
    with var pair = jitWithRetval()
    {
        .a += 1
        .b += 2
    }

    return pair.a * 100 + pair.b
}

func jitWithRetvalUndefined()->struct { a, b: s32 }
{
    with var result: #returntype
    {
        .a = 55
        .b = 89
    }

    return result
}

func jitWithLetPointer()->s32
{
    var point    = jitWithVarMakePoint(10, 20)
    with let ptr = ref point
    {
        .x += 3
        .y += 4
    }

    return ptr.x * 100 + ptr.y
}

var JitWithDockGlobalWidget: JitWithDockWidget
var JitWithDockGlobalOwner:  JitWithDockOwner

func jitWithMakeDockWidgetPtr()->*JitWithDockWidget
{
    return ref JitWithDockGlobalWidget
}

func jitWithMakeDockOwnerPtr()->*JitWithDockOwner
{
    return ref JitWithDockGlobalOwner
}

func jitWithAutoUsingMemberReturnBindingConflict()->*JitWithDockOwner
{
    JitWithDockGlobalWidget.dockStyle = .None
    JitWithDockGlobalWidget.value     = 0
    JitWithDockGlobalOwner.widgetPtr  = null
    let owner = jitWithMakeDockOwnerPtr()

    with owner.widgetPtr = jitWithMakeDockWidgetPtr()
    {
        .dockStyle = .Center
        .value     = 23
    }

    return owner
}

func jitWithAutoUsingMemberReturnBindingConflictValue()->s32
{
    let owner  = jitWithAutoUsingMemberReturnBindingConflict()
    let widget = unwrap owner.widgetPtr
    if widget.dockStyle == .Center
    {
        return widget.value
    }
    return 0
}

#test
{
    const value = #run jitWithAnonymous()
    Swag.require(value == 813)
}

#test
{
    const pair = #run jitWithRetval()
    Swag.require(pair.a == 21)
    Swag.require(pair.b == 34)
}

#test
{
    const value = #run jitWithLocalInit()
    Swag.require(value == 2236)
}

#test
{
    const pair = #run jitWithRetvalUndefined()
    Swag.require(pair.a == 55)
    Swag.require(pair.b == 89)
}

#test
{
    const value = #run jitWithLetPointer()
    Swag.require(value == 1324)
}

#test
{
    const value = #run jitWithAutoUsingMemberReturnBindingConflictValue()
    Swag.require(value == 23)
}
