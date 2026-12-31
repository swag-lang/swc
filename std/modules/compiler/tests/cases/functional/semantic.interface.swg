#global #[Swag.StrictSafety]
// Checks the interfaces: what implements them, their methods, and the conversions from and to dynamic values.

// An interface refers to an object, and calls the methods its struct gives, or those it writes itself.
#test
{
    let source =
        """
            interface Shape { mtd area(scale: s32 = 1)->s32
             mtd name()->string => "shape" }
            struct Square { side: s32 = 3 }
            impl Shape for Square { mtd impl area(scale: s32)->s32 => .side * .side * scale }
            struct Line { length: s32 = 7 }
            impl Shape for Line { mtd impl area(scale: s32)->s32 => .length * scale - .length * scale
             mtd impl name()->string => "line" }
            func show(shape: Shape) { Swag.print(shape.name(), shape.area(), shape.area(2), shape.area(scale: 3)) }
            #main {
             var square: Square
             var line:   Line
             show(square)
             show(line)
             let shape: Shape = square
             square.side = 5
             Swag.print(shape.area(), square.Shape.area(2), square.Shape.name(), shape.buffer == ref square)
            }
            """
    expectOutput(source, "shape91827line0002550shapetrue")
}

// The object can be a pointer, or what a struct lends with `using`, by value or by address.
#test
{
    let source =
        """
            interface Reader { mtd read()->s32 }
            struct Base { value: s32 = 1 }
            impl Reader for Base { mtd impl read()->s32 => .value }
            struct Whole { before: u64
             using base: Base }
            struct Link { using next: *Base }
            func take(reader: Reader)->s32 => reader.read()
            func through(base: *Base)->s32 { let reader: Reader = base
             return reader.read() }
            #main {
             var whole: Whole
             var base = Base{4}
             var link = Link{ref base}
             whole.value = 2
             Swag.print(through(ref base), take(whole), take(ref whole), take(link), take(ref base), whole.Reader.read())
             base.value = 6
             Swag.print(take(link))
            }
            """
    expectOutput(source, "4224426")
}

// One that can be null is tested by its table, and a null pointer gives a null interface.
#test
{
    let source =
        """
            interface Reader { mtd read()->s32 }
            struct Item { value: s32 = 8 }
            impl Reader for Item { mtd impl read()->s32 => .value }
            struct Holder { reader: maybe Reader }
            func from(item: maybe *Item)->maybe Reader { return item }
            #main {
             var item: Item
             var holder: Holder
             Swag.print(holder.reader == null, from(null) == null, from(ref item) == null)
             holder.reader = item
             if let reader = holder.reader { Swag.print(reader.read()) }
             if holder.reader { Swag.print(holder.reader.read()) }
             Swag.print(from(null)?.read() orelse 9, from(ref item)?.read() orelse 9)
             let first: Reader = item
             let second = first
             Swag.print(first == second)
             let empty = Swag.makeInterface(null, Item, Reader)
             Swag.print(empty == null, (catch cast(maybe *Item, empty) orelse null) == null)
            }
            """
    expectOutput(source, "truetruefalse8898truefalsetrue")
}

// What a dynamic value holds gives the interfaces it implements, and an interface gives its object and the others.
#test
{
    let source =
        """
            interface Reader { mtd read()->s32 }
            interface Named { mtd name()->string }
            struct Item { value: s32 = 8 }
            impl Reader for Item { mtd impl read()->s32 => .value }
            impl Named for Item { mtd impl name()->string => "item" }
            struct Other { value: s32 }
            func kind(value: any)->string { switch value { case Reader as reader: return reader.read() == 8 ? "reader" : "changed"
             case string: return "string"
             default: return "other" } }
            #main {
             var item: Item
             let boxed: any = ref item
             let reader: Reader = item
             Swag.print(boxed is Reader, boxed is Item, reader is Item, reader is Other, reader is Named, Item is Reader, Other is Reader)
             Swag.print(kind(ref item), kind("text"), kind(5), kind(reader))
             Swag.print((assume cast(Named, reader)).name(), (assume cast(Reader, boxed)).read(), Swag.kindOf(reader) == Item)
             if reader is Item as found { found.value = 9 }
             Swag.print(item.value, kind(ref item), (assume cast(*Item, reader)).value)
            }
            """
    expectOutput(source, "truetruetruefalsetruetruefalsereaderstringotherreaderitem8true9changed9")
}

// The struct can be an instance, and the interface that of a constraint.
#test
{
    let source =
        """
            interface Reader { mtd read()->s32 }
            struct Cell!{T} { value: T }
            impl Reader for Cell { mtd impl read()->s32 => cast(s32, .value) + cast(s32, #sizeof(T)) }
            struct Closed { value: s32 }
            impl Reader for Closed { mtd impl read()->s32 when false => .value }
            func read!{T}(value: *T)->s32 when T is Reader { let reader: Reader = value
             return reader.read() }
            func box!{T}(value: T)->s32 { var cell = Cell!{T}{value}
             return cell.Reader.read() }
            #main {
             var cell = Cell!{u8}{3}
             Swag.print(read(ref cell), box(4_s64), box(5.0), Cell!{s32} is Reader, Closed is Reader)
            }
            """
    expectOutput(source, "4129truefalse")
}

// An interface can name the struct that starts what implements it, whose members it has.
#test
{
    let source =
        """
            struct Node { id: s32 = 5 }
            impl Node { mtd twice()->s32 => .id * 2 }
            interface Drawn is Node { mtd draw()->s32 }
            struct Button { using node: Node
             size: s32 = 3 }
            impl Drawn for Button { mtd impl draw()->s32 => .size + .id }
            #main {
             var button: Button
             let drawn: Drawn = button
             let node: *Node = drawn
             drawn.id = 6
             Swag.print(drawn.draw(), drawn.id, drawn.twice(), node.id)
            }
            """
    expectOutput(source, "96126")
}

// A method can fail, give back a struct, take a move, and call the others. All of it works during compilation.
#test
{
    let source =
        """
            interface Store { mtd get(index: u64)->struct {value: s32, isLast: bool} fail
             mtd count()->u64 }
            struct Table { values: [3] s32 = [4, 5, 6] }
            impl Store for Table { mtd impl get(index: u64)->struct {value: s32, isLast: bool} fail { if index >= .count() { fail "too far" }
             return {.values[index], index + 1 == .count()} }
             mtd impl count()->u64 => .values.count }
            func total(store: Store)->s32 fail { var sum = 0
             for i in store.count() { let item = try store.get(i)
             sum += item.isLast ? item.value * 10 : item.value }
             return sum }
            func compute()->s32 { var table: Table
             return assume total(table) }
            const Sum = #run compute()
            #main {
             var table: Table
             let store: Store = table
             let missing = catch store.get(3) orelse {-1, false}
             Swag.print(Sum, assume total(store), missing.value)
            }
            """
    expectOutput(source, "6969-1")
}

// The description of a struct lists what it implements, and a table can be searched.
#test
{
    let source =
        """
            interface Reader { mtd read()->s32 }
            interface Other { mtd read()->s32 }
            struct Item { value: s32 = 8 }
            impl Reader for Item { mtd impl read()->s32 => .value }
            #main {
             let list = #typeof(Item).interfaces
             Swag.print(list.count, list[0].name, list[0].pointedType.name, list[0].pointedType.kind == .Interface, #sizeof(Reader))
             Swag.print(Swag.tableOf(Item, Reader) == list[0].value, Swag.tableOf(Item, Other) == null, Swag.tableOf(s32, Reader) == null)
            }
            """
    expectOutput(source, "1ReaderReadertrue16truetruetrue")
}

// What an implementation block refuses.
#test
{
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { }\n#main { var s: S\n let i: I = s\n discard i }",
                   "3:1 sema_err_interface_method_not_implemented: struct 'S' does not implement method 'a' of interface 'I'; [help] implement 'a' in this block, or give it a default body in the interface\n1:19 sema_note_interface_method_declared_here: interface method 'a' is declared here")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl b()->s32 => 1 }\n#main { }",
                   "3:25 sema_err_impl_method_not_in_interface: 'b' is marked 'impl', but interface 'I' has no method 'b'; [help] check the method name, or remove 'impl' to declare an ordinary method")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->f32 => 1 }\n#main { }",
                   "3:25 sema_err_impl_method_signature_mismatch: 'a' does not match the signature of interface method 'I.a'; [help] give it the same parameters and return type as the interface method\n1:19 sema_note_interface_method_declared_here: interface method 'a' is declared here")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl S for S { }\n#main { }",
                   "3:6 sema_err_impl_not_interface: implementation block needs an interface, but 'S' is a struct; [help] name an interface in the implementation header")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nenum E { A }\nimpl I for E { }\nimpl E for E { }\n#main { }",
                   "4:12 sema_err_impl_not_struct: implementation block needs a struct, but 'E' is an enum; [help] name a struct after 'impl'\n5:6 sema_err_impl_not_interface: implementation block needs an interface, but 'E' is an enum; [help] name an interface in the implementation header")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nnamespace N { }\nimpl I for N { }\nimpl N for N { }\n#main { }",
                   "4:12 sema_err_impl_not_struct: implementation block needs a struct, but 'N' is a namespace; [help] name a struct after 'impl'\n5:6 sema_err_impl_not_interface: implementation block needs an interface, but 'N' is a namespace; [help] name an interface in the implementation header")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { }",
                   "4:1 sema_err_interface_already_implemented: interface 'I' is already implemented for struct 'S'; [help] remove the duplicate implementation\n3:1 sema_note_other_implementation: previous implementation is here")
    expectMessages("struct S { x = 1 }\nimpl S { mtd impl a()->s32 => .x }\n#main { }",
                   "2:14 sema_err_method_impl_outside_interface: modifier 'impl' needs an interface implementation block; [help] move the method into 'impl <Interface> for <Type>', or remove 'impl' to declare an ordinary method")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x\n mtd opDrop() { } }\n#main { }",
                   "4:6 sema_err_spec_op_in_impl_for: operator overload 'opDrop' cannot be declared in an interface implementation block; [help] declare it in the struct's own 'impl' block instead")
    expectMessages("struct B { x = 1 }\nstruct S { y: s32\n using b: B }\ninterface I is B { }\nimpl I for S { }\n#main { }",
                   "5:1 sema_err_interface_base_not_embedded: interface 'I' needs its implementations to start with 'B', but 'S' does not; [help] embed 'B' as the first field of 'S' with 'using'")
    expectMessages("interface I is s32 { }\nstruct S { x = 1 }\nimpl I for S { }\n#main { }",
                   "1:16 sema_err_interface_base_not_struct: the base of interface 'I' needs a struct, found 's32'")
}

// What cannot become an interface, and what an interface does not have.
#test
{
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\n#main { var s: S\n let i: I = s\n discard i }",
                   "4:13 sema_err_cannot_cast_to_interface: cannot cast from 'S' to interface 'I', because the struct does not implement it; [help] implement 'I' for 'S', or use a different type")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nfunc f(i: I)->s32 => i.a()\n#main { var s: S\n Swag.print(f(s)) }",
                   "5:15 sema_err_cannot_cast_to_interface: argument 1 for call to 'f' cannot cast from 'S' to interface 'I', because the struct does not implement it; [help] implement 'I' for 'S', or use a different type")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\n#main { var s: S\n discard cast(I, s) }",
                   "4:10 sema_err_cannot_cast_to_interface: cannot cast from 'S' to interface 'I', because the struct does not implement it; [help] implement 'I' for 'S', or use a different type")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\n#main { var s: S\n discard cast(I, ref s) }",
                   "4:10 sema_err_fallible_cast_requires_handler: a dynamic cast needs 'try', 'catch', 'expect', or 'assume'; [help] handle the conversion error, or use 'assume cast' when compatibility is an established invariant")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { let i: I = S{5}\n Swag.print(i.a()) }",
                   "4:20 sema_err_cannot_cast_const: cannot cast from 'const S' to 'I', because it would remove the 'const' qualifier")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { let s = S{5}\n let i = cast(I, s)\n Swag.print(i.a()) }",
                   """
                       5:10 sema_err_cannot_cast_const: cannot cast from 'const S' to 'I', because it would remove the 'const' qualifier
                       4:13 sema_note_let_variable_declared_here: 'let' variable 's' is declared here
                       """)
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\nfunc f(p: *const S)->s32 { let i: I = p\n return i.a() }\n#main { var s: S\n Swag.print(f(ref s)) }",
                   "4:39 sema_err_cannot_cast_const: cannot cast from '*const S' to 'I', because it would remove the 'const' qualifier")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\nstruct T { using s: S }\nstruct U { using t: T }\n#main { var u: U\n let i: I = u\n Swag.print(i.a()) }",
                   "7:13 sema_err_cannot_cast_to_interface: cannot cast from 'U' to interface 'I', because the struct does not implement it; [help] implement 'I' for 'U', or use a different type")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { var s: S\n let i: I = s\n Swag.print(i.b()) }",
                   "6:15 sema_err_unknown_symbol: interface 'I' has no member 'b'")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { var s: S\n let i: I = s\n Swag.print(I.a(i)) }",
                   "6:17 sema_err_too_many_arguments: call to 'a' accepts 0 arguments, found 1")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { var s: S\n Swag.print(s.a()) }",
                   "5:15 sema_err_unknown_symbol: struct 'S' has no member 'a'")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\nfunc f(i: maybe I)->s32 => i.a()\n#main { var s: S\n Swag.print(f(s)) }",
                   "4:28 sema_err_nullable_member_access: member access through 'maybe I' dereferences a value that can still be null; [help] test the receiver against null, or use '?.' to skip the access. Use '!' only when null would break an invariant")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { var s: S\n let i: I = s\n let t = cast(*S, i)\n discard t }",
                   "6:10 sema_err_fallible_cast_requires_handler: a dynamic cast needs 'try', 'catch', 'expect', or 'assume'; [help] handle the conversion error, or use 'assume cast' when compatibility is an established invariant")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { var i: I\n Swag.print(i.a()) }",
                   "5:13 sema_err_definite_init_use: 'i' may be observed before it is definitely initialized; [help] assign it on every path before this use")
    expectMessages("interface I { mtd a()->s32 { return b() }\n mtd b()->s32 }\n#main { }",
                   "1:37 sema_err_unknown_symbol: unknown name 'b'")
    expectMessages("interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nimpl I for S { mtd impl a()->s32 when false => .x }\n#main { var s: S\n let i: I = s\n discard i }",
                   "5:13 sema_err_function_where_failed: cannot use function 'a' because its 'when' constraint evaluated to false; [help] choose arguments or generic parameters that satisfy the constraint\n3:34 sema_note_generic_where_declared_here: the constraint 'when false' is declared here")
}

// A cast to a type that the object does not have stops the program.
#test
{
    let source = "interface I { mtd a()->s32 }\nstruct S { x: s32 = 4 }\nstruct T { x: s32 }\nimpl I for S { mtd impl a()->s32 => .x }\n#main { var s: S\n let i: I = s\n let t = assume cast(*T, i)\n discard t }"
    expectTrap(source, .InvalidCast, 7, 17)
}

// The default methods of an interface need not use their parameters.
#test
{
    let source =
        """
            interface I { mtd a(list: s32, item: s32) {}
            mtd b(list: s32)->bool => true }
            struct S {}
            impl I for S {}
            #main { var s: S
                let i: I = ref s
                i.a(1, 2)
                Swag.print(i.b(2)) }
            """
    expectOutput(source, "true")
}

// A method that never fails implements one that can.
#test
{
    let source =
        """
            interface IReader
            {
                mtd read(n: s32)->s32 fail,
            }
            struct Plain
            {
                base: s32
            }
            impl IReader for Plain
            {
                mtd impl read(n: s32)->s32 => .base + n
            }
            #main
            {
                var plain = Plain{1}
                let reader: IReader = ref plain
                Swag.print(expect reader.read(3), "\\n")
            }
            """
    expectOutput(source, "4\n")
}
