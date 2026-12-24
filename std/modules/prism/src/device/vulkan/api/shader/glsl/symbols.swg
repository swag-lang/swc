#global internal
#global namespace Vulkan.Shader.Glsl

using Core

enum DeclarationKind: u8
{
    Variable        // `id` is a pointer: a global or a local variable. `type` is the type of the value.
    Constant        // `id` is a constant, or the value of a `const` local.
    BlockMember     // Member `index` of the nameless block whose variable is `id`.
    Struct          // `type` is the struct.
    Function        // `index` is the [[FunctionSymbol]]; overloads are chained by `next`.
}

// What a qualifier lets an expression do with a variable, and how it does it.
#[Swag.EnumFlags]
enum AccessFlags: u16
{
    ReadOnly     // No assignment: `const`, `in`, `uniform`, `readonly`.
    WriteOnly
    Coherent
    Volatile
    Restrict
    NonUniform
    Precise
}

// A name declared by the shader.
struct Declaration
{
    kind:    DeclarationKind
    storage: SpvStorage
    access:  AccessFlags
    name:    NameId
    type:    TypeId
    id:      Ref
    index:   u32
    order:   u32     // Token index from which the name is visible.
    next:    u32     // Place of the previous declaration of that name plus one, or zero.
}

enum ParameterMode: u8
{
    In
    ConstIn
    Out
    InOut
    Pointer     // An opaque or unsized argument passed by pointer, as glslang does.
}

struct Parameter
{
    name:   NameId     // Zero when unnamed.
    type:   TypeId
    mode:   ParameterMode
    access: AccessFlags
}

// A function of the shader. A prototype and its definition share one.
struct FunctionSymbol
{
    name:       NameId
    returnType: TypeId
    first:      u32     // First parameter in [[Scope.parameters]].
    count:      u32
    function:   u32     // Place in [[ShaderModule.functions]].
    globalId:   Ref     // Its entry of [[ShaderModule.globals]].
    order:      u32     // Token index from which it can be called.
    bodyBegin:  u32     // Token index of the left brace of the body, zero without one.
    bodyEnd:    u32     // Token index of the matching right brace.
}

// The global names of a shader. Bodies read it from several threads once it is complete, and see
// only the declarations whose `order` precedes them.
struct Scope
{
    entries:    Array!{Declaration}
    heads:      Array!{u32}     // By [[NameId]], place of the latest declaration plus one.
    functions:  Array!{FunctionSymbol}
    parameters: Array!{Parameter}
}
