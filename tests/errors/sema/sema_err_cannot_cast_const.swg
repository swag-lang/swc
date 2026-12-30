#global private

struct CannotCastConstBox
{
    value: s32
}

interface ICannotCastConst {}

impl ICannotCastConst for CannotCastConstBox {}

#test
{
    var xv: s32
    var x:  *s32       = ref xv
    var y:  *const s32 = ref xv

    var y0 = cast(*const s32, x)
    var x0 = cast(*s32, y0)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var xv: s32
    var x:  *const s32 = ref xv
    var y = cast(*u8, x)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var text: const cstring = cast(const cstring, ("abc").buffer)
    var bytes = cast([..] u8, text)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var bytes = cast([..] u8, cast(const cstring, ("abc").buffer))     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value = 1_s32
    let ptr: *const s32 = ref value
    let boxed = Swag.makeAny(ptr, s32)
    let data  = cast(*s32, boxed.buffer)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value = 1_s32
    let ptr: *const s32 = ref value
    let boxed = Swag.makeAny(ptr, s32)
    let data  = assume cast(*s32, boxed)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var data:  [2] u8        = [1, 2]
    let bytes: [..] const u8 = cast([..] const u8, data)
    let boxed                = Swag.makeAny(ref bytes, #type [..] const u8)
    let mutable              = assume cast([..] u8, boxed)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value             = 1_s32
    let ptr:   *const s32 = ref value
    var boxed: any        = Swag.makeAny(ptr, s32)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value = 1_s32
    let ptr: *const s32 = ref value
    let raw   = cast(*void, ptr)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    const data: [2] u8 = [1, 2]
    let ptr = cast([*] u8, data)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    const data: [2] u8 = [1, 2]
    let bytes = cast([..] u8, data)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    const value: CannotCastConstBox = {value: 1}
    let ptr = cast(*CannotCastConstBox, value)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    const data: [3] u8 = ['a'_u8, 'b'_u8, 0]
    let text = cast(cstring, data)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var data: [3] u8       = ['a'_u8, 'b'_u8, 0]
    let ptr:  [*] const u8 = cast([*] const u8, ref data[0])
    let text               = cast(cstring, ptr)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value: CannotCastConstBox        = {value: 1}
    let ptr:   *const CannotCastConstBox = ref value
    let itf                              = Swag.makeInterface(ptr, CannotCastConstBox, ICannotCastConst)
    let raw                              = cast(maybe *CannotCastConstBox, itf.buffer)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var data: [3] u8        = ['a'_u8, 'b'_u8, 0]
    let text: const cstring = cast(const cstring, ref data[0])
    let boxed               = Swag.makeAny(ref text, const cstring)
    let mutable             = assume cast(cstring, boxed)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value: CannotCastConstBox        = {value: 1}
    let ptr:   *const CannotCastConstBox = ref value
    let itf                              = Swag.makeInterface(ptr, CannotCastConstBox, ICannotCastConst)
    let boxed                            = Swag.makeAny(ref itf, const ICannotCastConst)
    let mutable                          = assume cast(ICannotCastConst, boxed)     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var data:  [3] u8        = ['a'_u8, 'b'_u8, 0]
    let text:  const cstring = cast(const cstring, ref data[0])
    var boxed: any           = text     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    const value: CannotCastConstBox = {value: 1}
    var itf: ICannotCastConst = value     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value: CannotCastConstBox        = {value: 1}
    let ptr:   *const CannotCastConstBox = ref value
    var itf:   ICannotCastConst          = deref ptr     // swc-expected-error {{sema_err_cannot_cast_const}}
}

#test
{
    var value:     CannotCastConstBox        = {value: 1}
    let reference: *const CannotCastConstBox = ref value
    let itf                                  = Swag.makeInterface(reference, CannotCastConstBox, ICannotCastConst)
    let raw                                  = cast(maybe *CannotCastConstBox, itf.buffer)     // swc-expected-error {{sema_err_cannot_cast_const}}
}
