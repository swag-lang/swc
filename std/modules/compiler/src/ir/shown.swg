#global #[Swag.StrictSafety]
#global public

using Core

// Names the families of types that a debugger tells apart.
enum IrShownKind: u8
{
    Opaque          // Bytes that nothing describes
    Bool            // One byte, 0 or 1
    Character       // A Unicode character on four bytes
    Text            // One byte of a text
    Signed          // An integer that can be negative
    Unsigned        // An integer that cannot
    Float           // A float
    Address         // The address of a value of type `element`, or of anything when it is [[Compiler.NoValue]]
    Array           // `count` values of type `element`
    Structure       // Members at their own places
    Union           // Members that share the same place
    Enumeration     // One value among its members, stored as `element`
    Function        // Code that returns a value of type `element`, or nothing
}

// Describes a type of the sources to a debugger.
struct IrShownType
{
    public name:    String            // Name in the source
    public kind:    IrShownKind       // Family
    public size:    u64               // Size in bytes
    public element: u32 = NoValue     // Type it is made from, or [[Compiler.NoValue]]
    public count:   u64               // Number of elements of an array
    public first:   u32               // First of its members in [[Compiler.IrShown.members]]
    public members: u32               // Number of members
}

// Describes a field of a structure or of a union, a value of an enumeration, or a parameter of a function type.
struct IrShownMember
{
    public name:  String     // Name, or nothing for a parameter
    public type:  u32        // Type
    public value: u64        // Offset of the field in bytes, or bits of the value
}

// Describes a variable of the module to a debugger.
struct IrShownGlobal
{
    public name:     String     // Full name, such as `Module.count`
    public type:     u32        // Type
    public offset:   u64        // Place in [[Compiler.IrModule.data]]
    public position: u32        // Its declaration, as in [[Compiler.IrInst.position]]
}

// Describes a variable of a function to a debugger.
//
// It is in a stack variable whose [[Compiler.IrSlot.isShown]] is set.
struct IrShownVariable
{
    public name:        String     // Name in the source
    public type:        u32        // Type
    public slot:        u32        // Stack variable that holds it
    public offset:      u32        // Place in it
    public isIndirect:  bool       // The stack variable holds its address
    public isParameter: bool       // The caller gives its value
    public position:    u32        // Its declaration, as in [[Compiler.IrInst.position]]
    public last:        u32        // Last position of the code that can name it; the first one is `position`
}

// Describes the types and the variables of a module to a debugger. It is empty without debug information.
struct IrShown
{
    public types:   Array!{IrShownType}       // Types, each one once
    public members: Array!{IrShownMember}     // Members of every type
    public globals: Array!{IrShownGlobal}     // Variables of the module
}

impl IrShown
{
    // Returns the members of a type.
    mtd const membersOf(type: *const IrShownType)->[..] const IrShownMember
    {
        return .members.toSlice()[type.first until type.first + type.members]
    }
}
