#global private

struct SubobjectPointerCommand
{
    id: s32
    using params: union
    {
        shader: struct{ shader: maybe *s32 }
    }
}

var subobjectPointerGlobal = 41
var subobjectPointerSaved: maybe *s32

#[Swag.NoInline]
func subobjectPointerSet(shader: maybe *s32)
{
    subobjectPointerSaved = shader
}

#[Swag.NoInline]
func subobjectPointerExecute(cmd: SubobjectPointerCommand)
{
    let params = ref cmd.shader
    subobjectPointerSet(params.shader)
}

#[Swag.NoInline]
func subobjectPointerExecuteDirect(cmd: SubobjectPointerCommand)
{
    subobjectPointerSet((ref cmd.shader).shader)
}

#test
{
    var cmd: SubobjectPointerCommand
    cmd.shader.shader = ref subobjectPointerGlobal
    subobjectPointerExecute(cmd)
    Swag.require(subobjectPointerSaved == ref subobjectPointerGlobal)
    subobjectPointerExecuteDirect(cmd)
    Swag.require(subobjectPointerSaved == ref subobjectPointerGlobal)
}

func subobjectPointerRejectLocal()
{
    var local = 7
    var cmd: SubobjectPointerCommand
    cmd.shader.shader = ref local
    subobjectPointerExecute(cmd)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func subobjectPointerRejectLocalDirect()
{
    var local = 7
    var cmd: SubobjectPointerCommand
    cmd.shader.shader = ref local
    subobjectPointerExecuteDirect(cmd)     // swc-expected-error {{sanity_err_borrow_escape}}
}
