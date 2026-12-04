#global private

// A generic struct is a family of types. A value needs one of its specializations, and a
// specialization written in the source names what it lacks or what it has too many of.

struct(var T) GenericFamilyBox
{
    value: T
}

struct(var T, var U) GenericFamilyPair
{
    first:  T
    second: U
}

struct(var T = s32) GenericFamilyDefault
{
    value: T
}

struct GenericFamilyHolder
{
    box: GenericFamilyBox     // swc-expected-error {{sema_err_generic_struct_needs_args}}
}

func genericFamilyBare()
{
    var box: GenericFamilyBox     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard box
}

func genericFamilyMissing()
{
    var pair: GenericFamilyPair!{s32}     // swc-expected-error {{sema_err_generic_struct_missing_arg}}
    discard pair
}

func genericFamilyTooMany()
{
    var box: GenericFamilyBox!{s32, bool}     // swc-expected-error {{sema_err_generic_struct_too_many_args}}
    discard box
}

func genericFamilyDefault()->s32
{
    var value: GenericFamilyDefault
    value.value = 3
    return value.value
}

// The family is rejected where it is written, whether or not a value initializes it: an
// initializer cannot supply the generic arguments.

var genericFamilyGlobal: GenericFamilyBox = {value: 7_s32}     // swc-expected-error {{sema_err_generic_struct_needs_args}}

alias GenericFamilyAlias = GenericFamilyBox

func genericFamilyNamedInit()
{
    var box: GenericFamilyBox = {value: 7_s32}     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard box
}

func genericFamilyPositionalInit()
{
    var box: GenericFamilyBox = {7_s32}     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard box
}

func genericFamilySpecializedInit()
{
    let box: GenericFamilyBox = GenericFamilyBox!{s32}{value: 7}     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard box
}

func genericFamilyLocalStruct()
{
    struct(var T) GenericFamilyLocal
    {
        value: T
    }

    let box: GenericFamilyLocal = {value: 7_s32}     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard box
}

func genericFamilyThroughAlias()
{
    var box: GenericFamilyAlias = {value: 7_s32}     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard box
}

func genericFamilyArray()
{
    var boxes: [2] GenericFamilyBox     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard boxes
}

func genericFamilyParameter(box: GenericFamilyBox)->s32     // swc-expected-error {{sema_err_generic_struct_needs_args}}
{
    discard box
    return 0
}

func genericFamilyParameterDefault(box: GenericFamilyBox = {value: 7_s32})     // swc-expected-error {{sema_err_generic_struct_needs_args}}
{
    discard box
}

func genericFamilyReturn()->GenericFamilyBox     // swc-expected-error {{sema_err_generic_struct_needs_args}}
{
    return {value: 7_s32}
}

func genericFamilyLambdaReturn()
{
    let make = func()->GenericFamilyBox { return {value: 7_s32} }     // swc-expected-error {{sema_err_generic_struct_needs_args}}
    discard make
}

// Inside the struct's own declarations, the family names the specialization being built.

impl GenericFamilyBox
{
    func copyOf(other: GenericFamilyBox)->GenericFamilyBox
    {
        return other
    }
}

func genericFamilyMethod()->s32
{
    let box = GenericFamilyBox!{s32}.copyOf({value: 7})
    return box.value
}
