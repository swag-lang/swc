#global private

using Core

#test
{
    var work: DriverWorkspace
    const Source = """
                   struct Push { count, target: u32 }
                   struct Other { target, count: u32 }

                   namespace Example
                   {
                       #[Swag.Shader.Compute(4)]
                       func fill!{Count: u32}(_: Push) {}
                   }

                   #[Swag.Macro]
                   func bind!{T}(entry: #code, push: T)->*const Swag.ShaderCode
                   {
                       return Swag.shaderOf(entry, T)
                   }

                   #[Swag.Macro]
                   func forward!{T}(entry: #code, push: T)->*const Swag.ShaderCode
                   {
                       return bind(entry, push)
                   }
                   """
    work.add("good.swg", String.join(Source, "\n", """
                                            #main
                                            {
                                                let code = forward(Example.fill!{13}, Push{13, 0})
                                                Swag.require(code.arguments[0] == 13)
                                                Swag.require(code.constantSize == #sizeof(Push))
                                            }
                                            """))
    let accepted = work.run("run -f good.swg")
    Swag.require(Utf8.contains(accepted, "exit 0"), accepted.toString())

    work.add("bad.swg", String.join(Source, "\n", """
                                           #main
                                           {
                                               discard forward(Example.fill!{13}, Other{13, 0})
                                           }
                                           """))
    let refused = work.run("sema -f bad.swg")
    Swag.require(Utf8.contains(refused, "sema_err_shader_push_type"), refused.toString())
    Swag.require(Utf8.contains(refused, "'Other'") and Utf8.contains(refused, "'Push'"), refused.toString())
}
