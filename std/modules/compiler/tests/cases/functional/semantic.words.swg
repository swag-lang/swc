#global #[Swag.StrictSafety]
// Words and instructions that the compiler replaces by a value.

#test
{
    let source =
        """
            namespace N
            {
                struct S { x: s32 }
                impl S { mtd g()->string => #scopename }
                func f()->string => #scopename
            }
            func f()->string => #scopename
            #main { let s = N.S{1}
             Swag.print(#cpu, " ", #cfg, " ", f(), " ", N.f(), " ", s.g()) }
            """
    expectOutput(source, "x86_64 devmode f N.f N.S")
}

#test
{
    let source =
        """
            #[Swag.Macro] func mac()->string { return #scopename }
            #[Swag.Mixin] func mix(r: *string) { deref r = #scopename }
            namespace N
            {
                struct S!{T} { x: T }
                impl S { mtd g()->string { var r = ""
                    mix(ref r)
                    Swag.print(mac(), " ")
                    return r } }
                func f()->string
                {
                    func k()->string => #scopename
                    var r = ""
                    mix(ref r)
                    Swag.print(mac(), " ", k(), " ")
                    return r
                }
            }
            #main { let s = N.S!{s32}{1}
             Swag.print(N.f(), " ")
             Swag.print(s.g()) }
            """
    expectOutput(source, "mac k N.f mac N.S")
}

#test
{
    let source =
        """
            const R = #runes("a€😀")
            #assert(R.count == 3 and #runes("").count == 0)
            #main { Swag.print(cast(u32, R[1]), " ", cast(u32, R[2])) }
            """
    expectOutput(source, "8364 128512")
}

#test
{
    let source =
        """
            enum E: u8 { A }
            alias F = E
            #main { var n = 2_u16
             n += 1
             Swag.print(#kindof(E), #kindof(F), #kindof(n), #kindof(E.A)) }
            """
    expectOutput(source, "u8u8u16u8")
}

#test
{
    let source =
        """
            struct S { x: s32 }
            enum E { A, B }
            var G = "a"
            #[Swag.Macro] func text(c: #code->s32)->string { return #stringof(c) }
            #main { var s: S
             s.x = 3
             Swag.print(#stringof(s.x), "|", #stringof(s), "|", #stringof("var ", G, ";"), "|", #stringof(E.B), "|", #stringof(2 * 3), "|", text(s.x + 1)) }
            """
    expectOutput(source, "x|s|var G;|1|6|s.x + 1")
}

// `#nameof`, `#typeof`, `#sizeof` and `#decltype` read a field through its struct.
#test
{
    let source =
        #raw """
            struct P { first: s32, second: f32 }
            func half()->#decltype(P.second) => 2
            #main { Swag.print(#nameof(P.second), " ", #stringof(#typeof(P.second)), " ", #sizeof(P.second), " ", half(), "\n") }
            """
    expectOutput(source, "second f32 4 2.0\n")
}
