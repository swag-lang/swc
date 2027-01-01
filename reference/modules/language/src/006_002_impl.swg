#global private
#global #[Swag.StrictSafety]

/**
# Struct Methods and Constants

In Swag, structs can encapsulate methods and constants within them using the 'impl' block.
This keeps related functionality close to the data it operates on.
*/

#[Swag.ExportType(.Methods)]     // Enable method reflection for this struct type
struct MyStruct
{
    x: s32 = 5      // Default 5
    y: s32 = 10     // Default 10
    z: s32 = 20     // Default 20
}

impl MyStruct
{
    const MyConst = true     // Constant in the struct's namespace

    func returnTrue() => true
}

/**
To access the constant or the function, use the 'MyStruct' namespace.
*/
#test
{
    Swag.require(MyStruct.MyConst)
    Swag.require(MyStruct.returnTrue())
}

/**
# Multiple 'impl' Blocks

Swag allows multiple 'impl' blocks for the same struct. Inside a method, `me` refers to the
current instance. An ordinary function in an `impl` can still take a named parameter of the
instance type and use UFCS.
*/

impl MyStruct
{
    // 'me' is the receiver's address: an implicit non-null '*MyStruct'
    mtd returnX() => me.x
    mtd returnY() => me.y

    // Explicit receiver name and type
    func returnZ(self: MyStruct) => self.z
}

/**
# Method Declarations

Declare instance methods with `mtd`; the compiler supplies the `me` receiver. Use `mtd const` for
a read-only receiver.
*/

impl MyStruct
{
    mtd methodReturnX() => me.x
    mtd methodReturnY() => .x
}

#test
{
    var c: MyStruct

    Swag.require(c.returnX() == 5)
    Swag.require(c.returnY() == 10)
    Swag.require(c.methodReturnX() == 5)
    Swag.require(c.methodReturnY() == 5)
    Swag.require(c.returnZ() == 20)
}

/**
# Method Reflection

To enable reflection on methods in an 'impl' block, annotate the struct with
'#[Swag.ExportType(.Methods)]'. The 'typeinfo' for the struct then exposes
a 'methods' slice. Each 'Swag.TypeValue' supplies the method name, function
type, attributes, and—when callable at runtime—the function pointer.
*/
alias ReflectedMyStructMethod = func(*MyStruct)->s32

#test
{
    #[Swag.Trusted("The type literal names the exported descriptor, and returnX has the declared method signature")]
    {
        let type    = assume cast(*const Swag.TypeInfoStruct, #type MyStruct)
        let methods = unwrap type.methods
        var returnX: maybe *const Swag.TypeValue

        for ref method in methods
        {
            if method.name == "returnX"
            {
                returnX = method
                break
            }
        }

        Swag.require(returnX != null)
        let method = returnX
        Swag.require(method.pointedType!.kind == .Func)

        var value: MyStruct
        let call = cast(ReflectedMyStructMethod, unwrap method.value)
        Swag.require(call(ref value) == 5)
    }
}
