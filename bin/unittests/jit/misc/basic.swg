#global private

struct S
{
    value: s32
}

#test
{
    const V = #run 100_s32 + 23_s32
    #assert(V == 123)
}

#test
{
    const V = #run Swag.compiler().compileString("const _x = 0")     // swc-expected-error {{sema_err_run_expr_void}}
}

#test
{
    const V = #run S{42}
    #assert(#typeof(V) == S)
}

#test
{
    const V = #run 40_s32 + 2_s32
    #assert(#typeof(V) == s32)
    #assert(V == 42)
}

#test
{
    const V = #run 40_s32 + 2_s32
    #assert(V == 0)     // swc-expected-error {{sema_err_compiler_assert}}
}

#test
{
    const V = #run unknownSymbol     // swc-expected-error {{sema_err_unknown_symbol}}
}

#test
{
    const V = #run deref Swag.compiler()     // swc-expected-error {{sema_err_deref_operand_type}}
}

#test
{
    const V = #run deref (Swag.compiler().unknownMethod)()     // swc-expected-error {{sema_err_unknown_symbol}}
}

//#[Swag.PrintMicro("pre-regalloc", "post-emit")]
#test
{
    const Cfg = #run deref unwrap Swag.compiler().getBuildCfg()
    #assert(#typeof(Cfg) == Swag.Build.Config)
    // const toto = #run Swag.compiler().compileString("toto")
}

#test
{
    const Cfg = #run deref unwrap (Swag.compiler().getBuildCfg)()
    #assert(#typeof(Cfg) == Swag.Build.Config)
}

#test
{
    const Cfg1 = #run deref unwrap Swag.compiler().getBuildCfg()
    const Cfg2 = #run deref unwrap Swag.compiler().getBuildCfg()
    #assert(#typeof(Cfg1) == Swag.Build.Config)
    #assert(#typeof(Cfg2) == Swag.Build.Config)
}

#test
{
    const Cfg = #run deref unwrap Swag.compiler().getBuildCfg()
    #assert(#typeof(Cfg) == s32)     // swc-expected-error {{sema_err_compiler_assert}}
}

#[Swag.PrintMicro(123)]     // swc-expected-error {{sema_err_cannot_cast}}
#test
{
    const Cfg = #run deref unwrap Swag.compiler().getBuildCfg()
}

#test
{
    const Cfg = #run deref unwrap Swag.compiler().getBuildCfg()
}

#test
{
    const Cfg = #run deref unwrap Swag.compiler().getBuildCfg()
}

#[Swag.PrintAst(1)]     // swc-expected-error {{sema_err_cannot_cast}}
#test
{
    const Cfg = #run deref unwrap Swag.compiler().getBuildCfg()
}

#test
{
    func localRun()->s64 { return 42_s64 }
    const V = #run localRun()
    #assert(#typeof(V) == s64)
    #assert(V == 42_s64)
}

#test
{
    func noArg()->s32 { return 1 }
    const V = #run noArg(0)     // swc-expected-error {{sema_err_too_many_arguments}}
}

#test
{
    const V = #run cast(s64, (40 + 2))
    #assert(#typeof(V) == s64)
    #assert(V == 42_s64)
}
