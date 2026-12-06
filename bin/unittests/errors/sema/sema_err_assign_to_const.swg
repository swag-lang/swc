#global private

struct WriteOnlyIndexBox
{
    first:  s32
    second: s32
}

impl WriteOnlyIndexBox
{
    mtd opIndexSet(index: s32, value: s32)
    {
        if index == 0
        {
            .first = value
        }
        else
        {
            .second = value
        }
    }
}

struct WriteOnlyIndexHolder
{
    value: WriteOnlyIndexBox
}

struct ConstAssignPair
{
    value: s32
}

struct ConstAssignArrayBox
{
    bytes: [2] u8
}

struct InlineConstAssignPayload
{
    total: s32
}

impl InlineConstAssignPayload
{
    mtd bump()
    {
        .total += 1
    }
}

#[Swag.Macro]
func macroAssignConstParam(payload: InlineConstAssignPayload)
{
    payload.total += 1     // swc-expected-error {{sema_err_assign_to_const}}
}

#[Swag.Macro]
func macroAssignSecondConstParam(first, second: InlineConstAssignPayload)
{
    second.total += first.total     // swc-expected-error {{sema_err_assign_to_const}}
}

#[Swag.Macro]
func macroNestedAssignConstParam(payload: InlineConstAssignPayload)
{
    macroAssignConstParam(payload)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}

#[Swag.Mixin]
func mixinAssignConstParam(values: [2] s32)
{
    values[1] += 1     // swc-expected-error {{sema_err_assign_to_const}}
}

#[Swag.Macro]
func macroForeachWriteConstParam(values: [2] s32)
{
    for ref value in values
    {
        deref value += 1     // swc-expected-error {{sema_err_assign_to_const}}
    }
}

#[Swag.Mixin]
func mixinForeachWriteConstParam(values: [2] s32)
{
    for ref value in values
    {
        deref value += 1     // swc-expected-error {{sema_err_assign_to_const}}
    }
}

func plainCallMutableMethod(payload: InlineConstAssignPayload)
{
    payload.bump()     // swc-expected-error {{sema_err_cannot_cast_const}}
}

func plainAssignConstParam(payload: InlineConstAssignPayload)
{
    payload.total += 1     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var box = WriteOnlyIndexBox{}
    box[0] = 7

    var holder = WriteOnlyIndexHolder{}
    holder.value[0] = 3

    #assert(#typeof(box) == WriteOnlyIndexBox)
}

#test
{
    const box = WriteOnlyIndexBox{}
    box[0] = 1     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var text: const cstring = cast(const cstring, ("abc").buffer)
    text[0] = 'A'_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var text: const cstring = cast(const cstring, ("abc").buffer)
    text[0] = 'A'_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var text: string = "abc"
    text[0] = 'A'_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var text: string = "abc"
    for ref value in text
    {
        deref value = 'A'_u8     // swc-expected-error {{sema_err_assign_to_const}}
    }
}

#test
{
    var text: const cstring = cast(const cstring, ("abc").buffer)
    for ref value in text
    {
        deref value = 'A'_u8     // swc-expected-error {{sema_err_assign_to_const}}
    }
}

#test
{
    var data:   [3] u8        = [1, 2, 3]
    let values: [..] const u8 = cast([..] const u8, data)
    values[0] = 9_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    let bytes = cast([..] const u8, cast(const cstring, ("abc").buffer))
    bytes[0] = 'A'_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var data: [3] u8       = [1, 2, 3]
    let ptr:  [*] const u8 = cast([*] const u8, ref data[0])
    ptr[0] = 9_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var value = 1_s32
    let ptr: *const s32 = ref value
    deref ptr = 2_s32     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var value = 1_s32
    let ptr: *const s32 = ref value
    deref cast(*const u32, ptr) = 2_u32     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var data:   [2] ConstAssignPair        = [{value: 1}, {value: 2}]
    let values: [..] const ConstAssignPair = cast([..] const ConstAssignPair, data)
    values[0].value = 9     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var data: [2] ConstAssignPair       = [{value: 1}, {value: 2}]
    let ptr:  [*] const ConstAssignPair = cast([*] const ConstAssignPair, ref data[0])
    ptr[0].value = 9     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var value: ConstAssignPair        = {value: 1}
    let ptr:   *const ConstAssignPair = ref value
    ptr.value = 9     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var data:   [2] ConstAssignPair        = [{value: 1}, {value: 2}]
    let values: [..] const ConstAssignPair = cast([..] const ConstAssignPair, data)
    let ptr = ref values[0].value
    deref ptr = 9     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var data:   [2] ConstAssignPair       = [{value: 1}, {value: 2}]
    let values: [*] const ConstAssignPair = cast([*] const ConstAssignPair, ref data[0])
    let ptr = ref values[0].value
    deref ptr = 9     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var data:   [1] ConstAssignArrayBox        = [{bytes: [1_u8, 2_u8]}]
    let values: [..] const ConstAssignArrayBox = cast([..] const ConstAssignArrayBox, data)
    let ptr = (values[0].bytes).buffer
    ptr[0] = 9_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var data:   [1] ConstAssignArrayBox       = [{bytes: [1_u8, 2_u8]}]
    let values: [*] const ConstAssignArrayBox = cast([*] const ConstAssignArrayBox, ref data[0])
    let ptr = (values[0].bytes).buffer
    ptr[0] = 9_u8     // swc-expected-error {{sema_err_assign_to_const}}
}

#test
{
    var values: [2] s32 = [1, 2]
    mixinAssignConstParam(values)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}

#test
{
    var payload = InlineConstAssignPayload{total: 41}
    macroNestedAssignConstParam(payload)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}

#test
{
    var payload = InlineConstAssignPayload{total: 41}
    macroAssignSecondConstParam(payload, payload)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}

#test
{
    var values: [2] s32 = [1, 2]
    macroForeachWriteConstParam(values)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}

#test
{
    var values: [2] s32 = [1, 2]
    mixinForeachWriteConstParam(values)     // swc-expected-note {{sema_note_expansion_invoked_here}}
}

#test
{
    var payload = InlineConstAssignPayload{total: 41}
    plainCallMutableMethod(payload)
}

#test
{
    var payload = InlineConstAssignPayload{total: 41}
    plainAssignConstParam(payload)
}
