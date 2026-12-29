// Checks programs whose results come from a choice of this compiler, and that nothing else confirms in full.

#test
{
    let source =
        """
            struct M { x: s32 }
            interface I { mtd answer()->s32, }
            impl I for M { mtd impl answer()->s32 => 42 }
            #[Swag.Strict]
            alias AI = I
            #[Swag.Strict]
            alias AP = *s32
            #[Swag.Strict]
            alias AC = *const s32
            #[Swag.Strict]
            alias AS = string
            #[Swag.Strict]
            alias AL = [..] const s32
            #[Swag.Strict]
            alias AF = func()->s32
            #[Swag.Strict]
            alias AR = [2] s32
            #[Swag.Strict]
            alias AN = s32
            func f()->s32 => 1
            func tI(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AI, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("I:", isIn ? "yes " : "no  ")
            }
            func tP(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AP, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("P:", isIn ? "yes " : "no  ")
            }
            func tC(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AC, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("C:", isIn ? "yes " : "no  ")
            }
            func tS(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AS, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("S:", isIn ? "yes " : "no  ")
            }
            func tL(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AL, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("L:", isIn ? "yes " : "no  ")
            }
            func tF(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AF, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("F:", isIn ? "yes " : "no  ")
            }
            func tR(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AR, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("R:", isIn ? "yes " : "no  ")
            }
            func tN(b: any)
            {
                var error: Swag.Error
                var isIn = true
                catch { discard try cast (AN, b) } into error
                if error.value() != null { isIn = false }
                Swag.print("N:", isIn ? "yes " : "no  ")
            }
            func all(b: any)
            {
                Swag.print(b is AI, b is AP, b is AC, b is AS, b is AL, b is AF, b is AR, b is AN, "  ")
                tI(b)
                tP(b)
                tC(b)
                tS(b)
                tL(b)
                tF(b)
                tR(b)
                tN(b)
                Swag.print("\\n")
            }
            #main
            {
                var m = M{1}
                var i: I = m
                var mp: maybe *s32
                var mi: maybe I = m
                var ms: maybe string = "a"
                var n = 3_s32
                var p: *s32 = ref n
                var s = "abc"
                var k: func()->s32 = ref f
                var r: [2] s32 = [1, 2]
                all(m)
                all(i)
                all(p)
                all(s)
                all(k)
                all(r)
                all(n)
                var ai = cast(AI, i)
                all(ai)
                var ap = cast(AP, p)
                all(ap)
                mp = p
                if n == 9 { mi = null
                    ms = null }
                all(Swag.makeAny(ref mp, #typeof(mp)))
                all(Swag.makeAny(ref mi, #typeof(mi)))
                all(Swag.makeAny(ref ms, #typeof(ms)))
                var at = cast(AS, s)
                all(at)
            }
            """
    expectOutput(source, "truefalsefalsefalsefalsefalsefalsefalse  I:yes P:no  C:no  S:no  L:no  F:no  R:no  N:no  \ntruefalsefalsefalsefalsefalsefalsefalse  I:yes P:no  C:no  S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsefalsefalsefalsefalsefalse  I:no  P:yes C:yes S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsefalsefalsefalsefalsefalse  I:no  P:no  C:no  S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsefalsefalsefalsefalsefalse  I:no  P:no  C:no  S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsefalsefalsefalsefalsefalse  I:no  P:no  C:no  S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsefalsefalsefalsefalsefalse  I:no  P:yes C:yes S:no  L:no  F:no  R:no  N:no  \ntruefalsefalsefalsefalsefalsefalsefalse  I:yes P:no  C:no  S:no  L:no  F:no  R:no  N:no  \nfalsetruefalsefalsefalsefalsefalsefalse  I:no  P:yes C:no  S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsefalsefalsefalsefalsefalse  I:no  P:yes C:yes S:no  L:no  F:no  R:no  N:no  \ntruefalsefalsefalsefalsefalsefalsefalse  I:yes P:no  C:no  S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsefalsefalsefalsefalsefalse  I:no  P:no  C:no  S:no  L:no  F:no  R:no  N:no  \nfalsefalsefalsetruefalsefalsefalsefalse  I:no  P:no  C:no  S:yes L:no  F:no  R:no  N:no  \n")
}

#test
{
    let source =
        """
            interface IM { mtd answer()->u32, }
            struct M { x: u32 }
            impl IM for M { mtd impl answer()->u32 => 42 }
            #[Swag.Strict]
            alias MA = IM
            func metadata(type: *const Swag.TypeInfoStruct)->maybe IM => Swag.makeInterface(null, type, IM)
            #main
            {
                var value = cast(maybe MA, metadata(#typeof(M)))
                if not value
                {
                    return
                }
                let boxed = Swag.makeAny(ref value, #typeof(value))
                Swag.print(#typeof(value).name, "|", boxed is MA, "|", boxed is IM, "\\n")
                let e = assume cast (MA, boxed)
                Swag.print(cast(IM, e).answer(), "\\n")
            }
            """
    expectOutput(source, "maybe IM|true|true\n42\n")
}

#test
{
    let source =
        """
            func h(a: s32, v: void...) {}
            #main { }
            """
    let expected =
        """1:19 sema_err_bad_variadic_element_type: type 'void' cannot be used as a typed variadic element; [help] use a storable element type"""
    expectMessages(source, expected)
}

// Looking at an argument to deduce a type proves nothing: the argument is evaluated again after it.
#test
{
    let source =
        """
            struct Button { on: bool }
            struct Options { follow: bool }
            struct Editor { link: maybe *Button, got: bool }
            impl Editor
            {
                mtd send!{T, V}(_: s32, v: V) { .got = v.follow }
                mtd follow(ed: *Editor) { ed.send!{Options}(1, {follow: ed.link!.on}) }
            }
            #main
            {
                var button = Button{on: true}
                var editor = Editor{link: ref button}
                var other: Editor
                other.follow(ref editor)
                Swag.print(editor.got, "\\n")
            }
            """
    expectOutput(source, "true\n")
}
