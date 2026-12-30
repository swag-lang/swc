#global #[Swag.StrictSafety]
// Errors that leave the function that made their text, and the ones nothing handles.

#test
{
    let source =
        """
            struct MyError { using base: Swag.BaseError }
            var buf: [4] u8
            func f1() fail
            {
                buf = [65, 66, 67, 68]
                fail MyError{{Swag.makeString(ref buf[0], 4)}}
            }
            func clobber()->u64 { var b: [64] u64
             for i in 64 { b[i] = 0x7070707070707070_u64 }
             var s = 0_u64
             for i in 64 { s ^= b[i] }
             buf = [0, 0, 0, 0]
             return s }
            #main
            {
                catch f1() as e { discard clobber()
                    if e is MyError as m { Swag.print(m.message orelse "null", "\\n") } }
                var saved: Swag.Error
                catch f1() into saved
                discard clobber()
                var other = saved
                saved.reset()
                discard clobber()
                catch { try other.raise() } as e { if e is MyError as m { Swag.print(m.message orelse "null", "\\n") } }
            }
            """
    expectOutput(source, "ABCD\nABCD\n")
}

#test
{
    let source =
        """
            func f1() fail { fail Swag.BaseError{"hello"} }
            #main { try f1() }
            """
    expectTrap(source, .Uncaught, 2, 15)
}

#test
{
    let source =
        """
            func f1() fail { buf = [65, 66, 67]
                fail Swag.makeString(ref buf[0], 3) }
            #main { try f1() }
            var buf: [3] u8
            """
    expectTrap(source, .Uncaught, 3, 15)
}

#test
{
    let source =
        """
            struct E2 { a: s32 }
            func f1() fail { fail E2{3} }
            #main { try f1() }
            """
    expectTrap(source, .Uncaught, 3, 15)
}

#test
{
    let source =
        """
            struct E2 { a: [..] const s32 }
            func f1() fail { let x = [1,2,3]
                fail E2{x} }
            func f2() fail { fail E2{} }
            #main { catch f1() {}
                catch f2() {} }
            """
    let expected =
        """
            4:23 sema_err_struct_cast_missing_field_no_default: struct literal for 'E2' is missing required field 'a'; [help] initialize 'a', or give it a default value in the struct declaration
            1:13 sema_note_required_struct_field_declared_here: required field 'a' is declared here
            """
    expectMessages(source, expected)
}

#test
{
    let source =
        """
            struct E2 { a: string, b: maybe string, c: string }
            var buf: [3] u8
            func f1(s: string) fail { buf = [65, 66, 67]
                fail E2{Swag.makeString(ref buf[0], 3), null, s} }
            func f2(s: string) fail { defer #fail { Swag.print("x") }
              catch f1(s) as e { buf = [0, 0, 0]
                  fail e } }
            #main { catch f2("abc") as e { if e is E2 as m { Swag.print(m.a, m.b == null, m.c) } }
            }
            """
    expectOutput(source, "xABCtrueabc")
}

#test
{
    let source =
        """
            #main { let a = 1.5_f64
             Swag.print(Swag.fusedMulAdd(a, 2, 1), " ", Swag.fusedMulAdd(1.0000001_f32, cast(f32, a), -1.5_f32))
             const B = Swag.fusedMulAdd(1.5, 2.0_f64, 1)
             Swag.print(" ", B)
            }
            """
    expectOutput(source, "4.0 0.00000018 4.0")
}

// The slices and the `any` of an error stay views, and its texts are copied.
#test
{
    let source =
        """
            struct E2 { a: [..] const s32, what: maybe any, text: string }
            var Kept: [3] s32 = [1, 2, 3]
            func f1(list: [..] const s32, what: any) fail { fail E2{list, what, "t"} }
            #main
            {
                catch { try f1(Kept, Kept[2]) } as error
                {
                    if error is E2 as e { Swag.print(e.a.count, e.a[1], " ", unwrap e.what, e.text) }
                }
            }
            """
    expectOutput(source, "32 3t")
}

#test
{
    let source =
        """
            struct E2 { a: [..] const s32 }
            func f1() fail { let x = [1,2,3]
                fail E2{x} }
            #main { catch f1() {} }
            """
    expectOutput(source, "")
}

#test
{
    let source =
        """
            struct E2 { a: [..] const s32 }
            func f1() fail { fail E2{[1, 2]} }
            #main { catch f1() {} }
            """
    expectOutput(source, "")
}
