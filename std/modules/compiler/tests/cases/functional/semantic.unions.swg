#global #[Swag.StrictSafety]
// Checks the unions, plain and tagged: their layout, their values, and the proofs that reading a case needs.

// A plain union gives one place to all its fields.
#test
{
    let source =
        """
            union Word { whole: u64, half: u32, text: maybe *u8 }
            union Wide { small: u8, large: [3] u64 }
            struct Pair!{T} { using bits: union { value: T, raw: u32 } }
            const Fixed = Word{half: 7}
            #main
            {
                union Local { x, y: f32 }
                var a = Word{whole: 0x1_0000_0002}
                Swag.print(a.half, " ", #sizeof(Word), " ", #sizeof(Wide), " ", Fixed.whole, "\\n")
                a.half = 9
                Swag.print(a.whole == 0x1_0000_0009, " ", Local{x: 3}.y, "\\n")
                var b = Word{whole: 0x1_0000_0009}
                Swag.print(a == b, " ")
                b.half = 8
                Swag.print(a == b, "\\n")
                var c: Pair!{f32}
                c.value = 1
                Swag.print(c.raw, " ", #offsetof(Pair!{f32}.raw), "\\n")
                var d: Word
                Swag.print(d.whole, "\\n")
            }
            """
    expectOutput(source, "2 8 24 7\ntrue 3.0\ntrue false\n1065353216 0\n0\n")
}

// A tagged union is built from one of its cases, and each way to test it lets the code read the payload.
#test
{
    let source =
        """
            enum Kind { None, Number, Text, Point, Other }
            struct Point { x, y: s32 }
            union Value(Kind)
            {
                case .Number:       number: s32 = 5
                case .Text:         text:   string
                case .Point:        point:  Point
                case .Other: other: struct { a: u8, b: f64 }
            }
            struct Box
            {
                id: u8
                using value: Value = .None
            }
            func make(n: s32)->Value
            {
                if n == 0 { return .None }
                return n < 0 ? .Text{"low"} : .Number{n}
            }
            func show(value: Value)
            {
                switch value
                {
                case .None:   Swag.print("none ")
                case .Number: Swag.print(value.number, " ")
                case .Text:   Swag.print(value.text, " ")
                case .Point:  Swag.print(value.point.x, ",", value.point.y, " ")
                case .Other:  Swag.print(value.other.a, "/", value.other.b, " ")
                }
            }
            func left(box: *Box)->s32 => box.point!.x
            func width(value: *Value)->s32
            {
                if value is .Point and value.point.x > 0 { return value.point.x }
                if not (value is .Number) { return 0 }
                return value.number
            }
            impl Box
            {
                mtd read()->s32
                {
                    if Swag.kindOf(me.value) == .Number { return .number }
                    switch Swag.kindOf(.value)
                    {
                    case .Point where .point.y == 0: return .point.x
                    default: return -1
                    }
                }
            }
            #main
            {
                show(make(0))
                show(make(-1))
                show(make(4))
                show(.Number)
                let p = Point{3, 4}
                show(.Point{p})
                show(.Point{x: 1, y: 2})
                show(.Other{a: 1, b: 0.5})
                show(value: .Text{"named"})
                Swag.print("\\n")
                var list: [3] Value = [.Number{1}, .None, .Point{x: 8, y: 0}]
                for ref item in list { Swag.print(width(item), " ") }
                for item in list where item is .Number { Swag.print(item.number, " ") }
                var box = Box{id: 1}
                Swag.print(box.read(), " ")
                box.value = .Point{x: 6, y: 0}
                box.point.x += 1
                Swag.print(box.read(), " ", box.point.x, " ")
                Swag.print(left(box), " ")
                box = {id: 2, value: .Number{9}}
                Swag.print(box.read(), " ", unwrap box.number, "\\n")
                Swag.print(#sizeof(Value), " ", #sizeof(Box), " ", #offsetof(Box.number), "\\n")
            }
            """
    expectOutput(source, "none low 4 5 3,4 1,2 1/0.50000000 named \n1 0 8 1 -1 7 7 7 9 9\n24 32 16\n")
}

// A constant names its case, so nothing is left to prove.
#test
{
    let source =
        """
            enum Kind: u8 { None, Number, Text }
            struct Holder { using value: union(Kind) { case .Number: number: s32, case .Text: text: string } = .Number{7} }
            const Kept = Holder{}
            #assert(Swag.kindOf(Kept.value) == .Number)
            #assert(Kept.value is .Number and not (Kept.value is .Text))
            #assert(Kept.number == 7)
            #main { Swag.print(Kept.number, " ", #sizeof(Holder), "\\n") }
            """
    expectOutput(source, "7 24\n")
}

// Only the field in use ends, is copied and is compared.
#test
{
    let source =
        """
            var ends, copies: s32
            struct Item { id: s32 }
            impl Item
            {
                mtd opDrop() { ends += .id }
                mtd opPostCopy() { copies += 1 }
            }
            enum Kind { None, Item, Plain, Text }
            union Value(Kind)
            {
                case .Item:  item:  Item
                case .Plain: plain: s32
                case .Text:  text:  string
            }
            struct Holder { value: Value = .None, tail: s32 }
            #main
            {
                scope
                {
                    var a = Holder{}
                    a.value = .Item{id: 1}
                    a.value = .Plain{100}
                    Swag.print(ends, " ")
                    a.value = .Item{id: 10}
                    var b = a
                    Swag.print(copies, " ", a.value == b.value, " ")
                    b.value = .Item{id: 20}
                    Swag.print(ends, " ", a.value == b.value, "\\n")
                }
                Swag.print(ends, "\\n")
                var c: Value = .Text{"ab"}
                let d: Value = .Text{"ab"}
                let e: Value = .Text{"ac"}
                let f: Value = .Plain{3}
                Swag.print(c == d, c == e, c == f, d == e, "\\n")
            }
            """
    expectOutput(source, "1 1 true 11 false\n41\ntruefalsefalsefalse\n")
}

// A case fits the parameters of a tagged union only, and generic unions have their own cases.
#test
{
    let source =
        """
            enum Kind { None, Number }
            union Value(Kind) { case .Number: number: s32 }
            union Maybe!{T}(Kind) { case .Number: value: T }
            func which(v: Value)->s32 => v is .Number ? 1 : 0
            func which(v: s32)->s32 => 10 + v
            func get(v: Maybe!{f64})->f64
            {
                Swag.assert(v is .Number)
                return v.value
            }
            struct Node!{T} { item: Maybe!{T} = .None }
            #main
            {
                let node = Node!{string}{item: .Number{"in"}}
                let text = node.item is .Number ? node.item.value : ""
                Swag.print(which(.Number{4}), which(.None), which(2), " ", get(.Number{1.5}), " ", text, "\\n")
            }
            """
    expectOutput(source, "1012 1.50000000 in\n")
}

// The rules of the declaration.
#test
{
    let source =
        """
            enum Kind { None, Number, Text }
            #[Swag.EnumFlags] enum Flags { A, B }
            enum Names: f32 { A = 1.0 }
            struct S1 { v: union(s32) { case 0: n: s32 } }
            struct S2 { v: union(Flags) { case .A: n: s32 } }
            struct S3 { v: union(Names) { case .A: n: s32 } }
            struct S4 { v: union(Kind) { case .Number: a: s32, case .Text, .Number: b: s32 } }
            struct S5 { v: union(Kind) { case .Number: a: s32, b: s32 } }
            union U6 { case 0: n: s32 }
            union U7(Kind) { case .Number: a, b: s32 }
            """
    expectMessages(source,
                   """
                       4:22 sema_err_tagged_union_tag_not_enum: a tagged union needs an enum as its tag, found 's32'
                       5:22 sema_err_tagged_union_tag_flags: a tagged union needs mutually exclusive tag values, but 'Flags' is a flags enum; [help] tag the union with an enum declared without '#[Swag.EnumFlags]'
                       6:22 sema_err_tagged_union_tag_not_integer: a tagged union needs an enum backed by an integer type, found 'Names'
                       7:64 sema_err_tagged_case_duplicate: tag value 'Kind.Number' already selects a member of this union
                       8:52 sema_err_tagged_member_without_case: member 'b' of a tagged union needs a 'case' label naming the tag values that select it
                       9:12 sema_err_tagged_case_outside_tagged_union: 'case' can only label a member of a tagged union; [help] give the union its tag type, as in 'union(Kind)'
                       10:32 sema_err_tagged_case_one_member: a 'case' label selects one member; [help] declare each member under its own 'case'
                       """)
}

// The rules of the values and of the proofs.
#test
{
    let source =
        """
            enum Kind { None, Number, Text, Point, More }
            struct Point { x, y: s32 }
            union Value(Kind)
            {
                case .Number: number: s32
                case .Text:   text:   string
                case .Point:  point:  Point
                case .More:   more:   s32 = 4
            }
            struct Holder { using value: Value = .None }
            func a0() { var g: Value = .None{1}
                discard g }
            func a1() { var g: Value = .Number{"x"}
                discard g }
            func a2() { var g: Value = .Text
                discard g }
            func a3() { var g: Value = .Number{1, 2}
                discard g }
            func a4() { var g: Value = .Point{1, "x"}
                discard g }
            func a5() { const Kept: Value = .Number{1}
                discard Kept.text }
            func a6() { discard Value{number: 1}
                discard 3_s32 is .Number }
            func a7() { var t: Value
                discard Swag.kindOf(t) }
            func b1(v: Value)->s32 { if v is .Text { return v.number }
                return 0 }
            func b2(v: Value)->s32 { if v is .Number { return unwrap v.number }
                return 0 }
            func b3(h: Holder) { if h.value is .Number { discard h.number
                discard h.text } }
            func b4(v: Value)
            {
                var a = v
                if a is .Text { for _ in 2 { discard a.text
                    a = .None } }
            }
            func b5(v: Value)
            {
                switch v
                {
                case .Number, .More: discard v.number
                case .Text: discard v.text
                fallthrough
                case .Point: discard v.point
                default: discard v.text
                }
            }
            func change(v: *Value) { deref v = .None }
            func b6(v: Value)
            {
                var a = v
                if a is .Point { change(ref a)
                    discard a.point.x }
            }
            func b7(v: Value)
            {
                var a = v
                while not (a is .Text) { a = v }
                if a is .Number or a is .More
                {
                    return
                }
                Swag.assert(a is .Point)
                discard a.point.x
            }
            func b8(v: Value)
            {
                switch v { case .Number: discard v.number
                    case .None: break }
            }
            """
    expectMessages(source,
                   """
                       11:28 sema_err_tagged_case_no_payload: case 'Kind.None' has no payload to initialize; [help] write the case without braces
                       13:36 sema_err_cannot_cast: cannot cast from 'string' to 's32'
                       15:28 sema_err_tagged_case_needs_payload: case 'Kind.Text' needs a payload, because 'text' has no default value; [help] initialize it with braces after the case
                       17:28 sema_err_tagged_case_scalar_payload: case 'Kind.Number' holds a single value in its braces, found 2
                       19:38 sema_err_cannot_cast: value for field 'y' of 'Point' has type 'string', but the field needs 's32'
                       22:18 sema_err_tagged_constant_case: this constant tagged union holds case 'Kind.Number', so payload 'text' is not active
                       23:21 sema_err_tagged_union_literal: a tagged union is built from one of its cases; [help] name the case with a leading dot, followed by its payload in braces when it has one
                       24:13 sema_err_tagged_is_subject: 'is' followed by a leading-dot case needs a tagged union, found 's32'
                       26:25 sema_err_definite_init_use: 't' may be observed before it is definitely initialized; [help] assign it on every path before this use
                       27:51 sema_err_tagged_payload_unproven: access to payload 'number' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
                       29:51 sema_err_tagged_case_already_proven: 'unwrap' asserts the active case of payload 'number', which is already proven here; [help] remove 'unwrap'
                       32:15 sema_err_tagged_payload_unproven: access to payload 'text' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
                       36:44 sema_err_tagged_payload_unproven: access to payload 'text' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
                       43:36 sema_err_tagged_payload_unproven: access to payload 'number' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
                       46:28 sema_err_tagged_payload_unproven: access to payload 'point' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
                       47:24 sema_err_tagged_payload_unproven: access to payload 'text' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
                       55:19 sema_err_tagged_payload_unproven: access to payload 'point' needs a proof that its case is the active one; [help] handle the active case with 'switch' or 'is'. Assert it only when a different case would break an invariant
                       70:5 sema_err_switch_complete_enum_not_exhaustive: switch on enum 'Kind' is not exhaustive; [help] add the missing enum cases and give each its intended behavior
                       70:5 sema_note_switch_missing_enum_value: missing enum value 'Kind.Text'
                       1:27 sema_note_switch_missing_enum_value_here: missing enum value is declared here
                       70:5 sema_note_switch_missing_enum_value: missing enum value 'Kind.Point'
                       1:33 sema_note_switch_missing_enum_value_here: missing enum value is declared here
                       70:5 sema_note_switch_missing_enum_value: missing enum value 'Kind.More'
                       1:40 sema_note_switch_missing_enum_value_here: missing enum value is declared here
                       """)
}

// A switch that ends a function handles the value zero of its enum too.
#test
{
    let source =
        """
            enum State { Ready = 1, Done }
            func missing(state: State)->bool
            {
                switch state { case .Ready: return true
                    case .Done: return false }
            }
            enum Whole { A, B }
            func whole(w: Whole)->s32
            {
                switch w { case .A: return 1
                    case .B: return 2 }
            }
            """
    expectMessages(source,
                   """
                       2:29 sema_err_missing_return: function 'missing' can reach its end without returning a 'bool'; [help] return a 'bool' value on the path shown
                       4:5 sema_note_switch_miss_continues: this switch does not guarantee a matching case, so control can reach the end of the function
                       """)
}

// Reading another case than the active one is found when the program runs too.
#test
{
    let source =
        """
            enum Kind { None, Number, Text }
            union Value(Kind) { case .Number: number: s32, case .Text: text: string }
            func read(v: Value)->s32 => unwrap v.number
            #main { Swag.print(read(.Number{3}))
                Swag.print(read(.None)) }
            """
    expectTrap(source, .WrongCase, 3, 38)
}

// A value that replaces an address in a constant leaves nothing of it, and one that keeps a part is refused.
#test
{
    let source =
        """
            struct Two { a, b: u64 }
            union Mixed { text: string, two: Two, low: u32 }
            const Name: Mixed = {text: "ab"}
            const Plain: Mixed = {text: "ab", two: {5, 6}}
            struct Kept { #[Swag.OperatorIgnore] note: string, tag: s32 }
            struct Outer { kept: Kept, id: s32 }
            #main
            {
                Swag.print(Name.text, " ", Plain.two.a, " ", Plain.low, " ", Name.low != 0, "\\n")
                let a = Outer{kept: {note: "a", tag: 1}, id: 2}
                let b = Outer{kept: {note: "b", tag: 1}, id: 2}
                Swag.print(a == b, "\\n")
            }
            """
    expectOutput(source, "ab 5 5 true\ntrue\n")
}

// The value that is replaced ends before the new one is copied.
#test
{
    let source =
        """
            var trace: u64
            struct Item { id: u64 }
            impl Item
            {
                mtd opDrop() { trace = trace * 16 + .id }
                mtd opPostCopy() { trace = trace * 16 + .id + 8 }
            }
            #main
            {
                var a = Item{1}
                let b = Item{2}
                trace = 0
                a = b
                Swag.print(trace, "\\n")
            }
            """
    expectOutput(source, "26\n")
}

// A plain union ends with the only field that has something to end. With two of them, nothing tells which.
#test
{
    let source =
        """
            var trace: u64
            struct Item { id: u64 = 3 }
            impl Item
            {
                mtd opDrop() { trace = trace * 16 + .id }
                mtd opPostCopy() { trace = trace * 16 + .id + 8 }
                mtd opPostMove() { trace = trace * 16 + 7 }
            }
            union Only { item: Item, whole: u64 }
            struct Holder { first: Only, second: union { item: Item, low: u8 } }
            func show() { while trace != 0 { Swag.print(trace & 15, ",")
                trace >>= 4 }
                Swag.print(" ") }
            func make(n: u64)->Only => {item: {n}}
            #main
            {
                scope
                {
                    var a: Only = {item: {1}}
                    var b = a
                    show()
                    a.item = {2}
                    show()
                    b = a
                    show()
                    let c = #move b
                    show()
                    a = make(6)
                    show()
                    let d = Holder{first: c, second: {item: {4}}}
                    show()
                    Swag.print(d.second.item.id, " ")
                }
                show()
            }
            """
    expectOutput(source, "9, 7,1, 10,1, 7, 7,2,7, 10, 4 6,2,2,4, ")
    expectMessages("struct Item { a: s32 }\nimpl Item { mtd opDrop() { } }\nunion Two { a, b: Item }\n#main { var t: Two\n    discard t }",
                   "3:16 sema_err_not_supported: a union with several fields that have a lifetime is not supported yet by this compiler")
}

// A member of an unnamed union has a default value too: the last one that is written stays.
#test
{
    let source =
        #raw """
            struct Range { using bounds: union { signed: struct { low: s32, high: s32 } = {low: 1, high: 2}, word: u32 = 7 } }
            #main { var r: Range
                let made = Range{}
                Swag.print(r.word, " ", made.signed.low, " ", r.signed.high, "\n") }
            """
    expectOutput(source, "7 7 2\n")
}

// A union can replace a part of the address that another field writes, but not in a constant.
#test
{
    let source =
        #raw """
            union U { a: string, b: u32 }
            #main { let mixed: U = {a: "x", b: 1}
                Swag.print(mixed.b, " ", mixed.a.count, "\n") }
            """
    expectOutput(source, "1 1\n")
    expectMessages("union U { a: string, b: u32 }\nconst Mixed: U = {a: \"x\", b: 1}",
                   "2:18 sema_err_expr_not_const: a value of type 'U' that is known at compile time cannot hold only a part of an address; [help] replace the whole address, or use a local variable")
}
