#global private

struct NonNullRequiresInitItem
{
    value: s32
}

struct NonNullRequiresInitGenericBox!{T}
{
    value: T
}

#test
{
    var values: [2] NonNullRequiresInitForwardHolder
    discard values     // swc-expected-error {{sema_err_definite_init_use}}
}

struct NonNullRequiresInitForwardHolder
{
    required: *NonNullRequiresInitItem
}

struct NonNullRequiresInitHolder
{
    required: *NonNullRequiresInitItem     // swc-expected-note {{sema_note_required_struct_field_declared_here}}
    count:    s32 = 7
}

struct NonNullRequiresInitNested
{
    holder: NonNullRequiresInitHolder
}

alias NonNullRequiresInitHolderAlias = NonNullRequiresInitHolder

struct NonNullRequiresInitSetTarget
{
    required: *NonNullRequiresInitItem
}

impl NonNullRequiresInitSetTarget
{
    mtd opSet(value: s32) { discard value }
}

var NonNullRequiresInitGlobal: *NonNullRequiresInitItem     // swc-expected-error {{sema_err_type_requires_init}}
var NonNullRequiresInitFallibleItem = NonNullRequiresInitItem{}

func nonNullRequiresInitRetval()->*NonNullRequiresInitItem
{
    var result: #returntype
    return result     // swc-expected-error {{sema_err_definite_init_use}}
}

func nonNullRequiresInitFallible()->*NonNullRequiresInitItem fail
{
    return ref NonNullRequiresInitFallibleItem
}

#test
{
    let value = catch nonNullRequiresInitFallible()     // swc-expected-error {{sema_err_catch_value_needs_fallback}}
    discard value
}

// 'orelse' supplies the replacement, so the result type needs no default.
#test
{
    let value = catch nonNullRequiresInitFallible() orelse ref NonNullRequiresInitFallibleItem
    #assert(#typeof(value) == *NonNullRequiresInitItem)
}

#test
{
    let value = expect nonNullRequiresInitFallible()
    #assert(#typeof(value) == *NonNullRequiresInitItem)
}

#test
{
    let value = cast(NonNullRequiresInitSetTarget, 1)     // swc-expected-error {{sema_err_type_requires_init}}
}

#test
{
    var values: [2] *NonNullRequiresInitItem
    discard values     // swc-expected-error {{sema_err_definite_init_use}}
}

#test
{
    var values: [2] NonNullRequiresInitHolder
    discard values     // swc-expected-error {{sema_err_definite_init_use}}
}

#test
{
    var item = NonNullRequiresInitItem{value: 1}
    let values: [2] NonNullRequiresInitHolder = [{required: ref item}]     // swc-expected-error {{sema_err_type_requires_init}}
}

#test
{
    var item = NonNullRequiresInitItem{value: 1}
    let values: [2, 2] NonNullRequiresInitHolder = [
        [{required: ref item}, {required: ref item}],
        [{required: ref item}]     // swc-expected-error {{sema_err_type_requires_init}}
        ]
}

#test
{
    var item = NonNullRequiresInitItem{value: 1}
    var ptr: *NonNullRequiresInitItem = ref item
    Swag.init(ref ptr)     // swc-expected-error {{sema_err_type_requires_init}}
}

#test
{
    var item  = NonNullRequiresInitItem{value: 1}
    var value = NonNullRequiresInitHolder{required: ref item}
    Swag.init(value)     // swc-expected-error {{sema_err_type_requires_init}}
}

// The diagnostic must point at the declaration itself, even when the check has to
// wait for the completion of a struct declared later in the file.
var NonNullLateGlobal: *NonNullLateStruct     // swc-expected-error {{sema_err_type_requires_init}}

struct NonNullLateStruct
{
    required: *NonNullRequiresInitItem
}

func nonNullStringFallible()->string fail
{
    return "ready"
}

// A type with no default value needs its replacement to be written.
#test
{
    let name = catch nonNullStringFallible()     // swc-expected-error {{sema_err_catch_value_needs_fallback}}
    discard name
}
