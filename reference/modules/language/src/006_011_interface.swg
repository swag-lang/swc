#global #[Swag.StrictSafety]
#global private

/**
Interfaces in Swag are virtual tables (lists of function pointers) that can be associated with a struct.

Unlike C++, the virtual table is not embedded in the struct; it is a separate object.
This lets you implement an interface for a struct without changing the struct.

The implementation is in the module of the interface, or in the module of the struct. Another module
cannot implement one for the other: whoever knows both of them then knows whether the struct has the
interface. Give the interface to a struct of your own that has the other one as a field.
*/

struct Point2
{
    x, y: f32
}

struct Point3
{
    x, y, z: f32
}

/**
# Interface Declaration
A line break or a comma can separate interface methods.
A comma can also follow the last method before the closing brace.
*/

interface IReset
{
    // First parameter must be 'me' when using 'func'
    mtd set(val: f32),

    // 'mtd' avoids specifying 'me'
    mtd reset(),
}

/**
# Implementing an Interface
Implement interface 'IReset' for 'Point2'.

The method modifier 'impl' belongs in an 'impl <Interface> for <Type>' block.
A plain 'impl <Type>' block declares ordinary methods; it cannot replace an
inherited interface method by marking a method 'impl'.
*/
impl IReset for Point2
{
    // Mark with 'impl' to implement an interface function
    mtd impl set(val: f32)
    {
        me.x = val
        me.y = val + 1
    }

    mtd impl reset()
    {
        me.x, me.y = 0
    }

    // Regular methods may also appear in this 'impl'
    mtd myOtherMethod() {}
}

/**
# Implementing the Interface for Another Struct
Implement 'IReset' for 'Point3'.
*/
impl IReset for Point3
{
    mtd impl set(val: f32)
    {
        me.x = val
        me.y = val + 1
        me.z = val + 2
    }

    mtd impl reset()
    {
        me.x, me.y, me.z = 0
    }
}

/**
# Using the Interface
Cast to the interface and call its methods.
*/
#test
{
    var pt2: Point2
    var pt3: Point3
    var itf = cast(IReset, pt2)
    itf.set(10)
    Swag.require(pt2.x == 10)
    Swag.require(pt2.y == 11)
    itf = cast(IReset, pt3)
    itf.set(10)
    Swag.require(pt3.x == 10)
    Swag.require(pt3.y == 11)
    Swag.require(pt3.z == 12)
    itf.reset()
    Swag.require(pt3.x == 0 and pt3.y == 0 and pt3.z == 0)
}

/**
# Accessing Interface Methods Directly
An 'impl I for T' publishes its functions under a scope named 'I' inside 'T', so
'value.I.method()' calls that implementation directly, without building an
interface value and without going through the virtual table.

This is the only place where the right-hand side of a dot names a scope rather
than a member, and it is what a call to a base implementation is written with: a
composed type reaches the implementation it wraps as 'me.base.IWnd.onResize(evt)'.
Because the scope shares the struct's member namespace, an interface name and a
field name cannot collide on the same struct.
*/
#test
{
    var pt2: Point2
    var pt3: Point3
    pt2.IReset.set(10)
    pt2.IReset.reset()
    pt3.IReset.set(10)
    pt3.IReset.reset()
}

/**
# Interface as a Type
An interface occupies two pointers: the object pointer and the method table pointer.
For a `maybe` interface, presence means that the method table is available.
A present interface can have no object, as when `Swag.makeInterface` receives `null`
for an implementation whose methods do not need instance storage.

`.buffer` yields a `maybe [*] void` or `maybe [*] const void` for an interface,
even if its method table is known to be present. Bind or check the pointer before using it.
*/
#test
{
    var pt2: Point2
    var pt3: Point3
    var itf = cast(IReset, pt2)
    #assert(#sizeof(itf) == 2 * #sizeof(maybe *void))

    // Retrieve the concrete type with 'Swag.kindOf'
    itf = cast(IReset, pt2)
    Swag.require(Swag.kindOf(itf) == Point2)
    itf = cast(IReset, pt3)
    Swag.require(Swag.kindOf(itf) == Point3)

    // Retrieve the concrete data with '.buffer'. These interfaces were made from instances.
    itf = cast(IReset, pt2)
    Swag.require(unwrap itf.buffer == ref pt2)
    itf = cast(IReset, pt3)
    Swag.require(unwrap itf.buffer == ref pt3)

    // The method table also describes a type without choosing an object.
    let withoutObject = Swag.makeInterface(null, Point2, IReset)
    Swag.require(Swag.kindOf(withoutObject) == Point2)
    Swag.require(withoutObject.buffer == null)
}

/**
# Default Implementation in Interfaces
Provide default bodies directly in the interface. If a struct does not override,
the default is used.
*/
interface ITest
{
    mtd isImplemented()->bool
    {
        return false
    }
}

/**
Override on 'Point2'; no override on 'Point3'.
*/
impl ITest for Point2
{
    mtd impl isImplemented()->bool
    {
        return true
    }
}

impl ITest for Point3 {}

/**
For 'Point3', 'isImplemented()' returns 'false' (the default).
*/
#test
{
    var v2: Point2
    var v3: Point3

    let i2 = cast(ITest, v2)
    Swag.require(i2.isImplemented())

    let i3 = cast(ITest, v3)
    Swag.require(not i3.isImplemented())
}

/**
# Interfaces with a Base

'interface I is Base' requires every implementation to start with 'Base': the first field,
embedded with 'using', or the first field of that first field. An implementation that does not
is rejected where it is declared.

An 'I' value then converts implicitly to a pointer to 'Base', and a member the interface does
not declare is read on the base. Code that holds forms through their interface reaches their
shared fields without casting each one.
*/

struct FormBase
{
    x, y:   s32
    frozen: bool
}

interface IForm is FormBase
{
    mtd area()->s32
}

struct FormBox
{
    using base: FormBase
    w, h:       s32
}

impl IForm for FormBox
{
    mtd area()->s32 => .w * .h
}

func moveForm(form: *FormBase, dx: s32)
{
    form.x += dx
}

#test
{
    var box  = FormBox{w: 2, h: 3}
    let form = cast(IForm, ref box)
    Swag.require(form.area() == 6)

    form.frozen = true
    moveForm(form, 5)
    Swag.require(box.frozen and box.x == 5)
}
