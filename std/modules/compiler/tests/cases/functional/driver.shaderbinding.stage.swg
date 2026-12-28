#global private

using Core

private const Header =
    """
        struct Push { count: u32 }
        namespace Example
        {
            #[Swag.Shader.Compute(4)]
            func fill!{Count: u32}(_: Push) {}

            #[Swag.Shader.Fragment]
            func paint(_: Push)->#simd [4] f32 => [0, 0, 0, 1]
        }

        #[Swag.Macro]
        func forward!{T}(entry: #code, push: T)->*const Swag.ShaderCode
        {
            return Swag.Shader.of!{T, .Compute}(entry)
        }
    """

// Both checked forms keep the same record as unchecked lookup. Verify the
// specialization and the graphics stage without linking any device module.
#test
{
    let source  = String.join(Header, "\n\n", """
                      #main
                      {
                          let code = forward(Example.fill!{13}, Push{13})
                          Swag.require(code == Swag.Shader.of!{Push}(Example.fill!{13}))
                          Swag.require(code == Swag.shaderOf(Example.fill!{13}, Push, .Compute))
                          Swag.require(code == Swag.Shader.of!{Push, Swag.Shader.Stage.Compute}(Example.fill!{13}))
                          Swag.require(code.arguments[0] == 13 and code.stage == .Compute)
                          let paint = Swag.Shader.of!{Push, .Fragment}(Example.paint)
                          Swag.require(paint.stage == .Fragment and paint == Swag.Shader.of(Example.paint))
                      }
                  """)
    var parsed  = ParsedSources.from([source.toString()])
    var program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == 2)
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    expectCompiledOutput(source.toString(), "")
}

// A forwarded #code argument must identify the original expression in the
// caller, even through the runtime macro and a second generic binding.
#test
{
    let source   = String.join(Header, "\n\n", """
                      #main
                      {
                          discard forward(Example.paint, Push{13})
                          discard Swag.shaderOf(Example.fill!{13}, Push, .Vertex)
                          discard Swag.Shader.of!{Push, .Fragment}(Example.fill!{13})
                          discard Swag.Shader.of!{u32, .Compute}(Example.fill!{13})
                          var stage = Swag.Shader.Stage.Compute
                          discard Swag.shaderOf(Example.fill!{13}, Push, stage)
                      }
                  """)
    let expected =
        """
            19:25 sema_err_shader_stage: the binding needs a 'Compute' shader, but the entry point has stage 'Fragment'
            20:31 sema_err_shader_stage: the binding needs a 'Vertex' shader, but the entry point has stage 'Compute'
            21:50 sema_err_shader_stage: the binding needs a 'Fragment' shader, but the entry point has stage 'Compute'
            22:48 sema_err_shader_push_type: the binding gives push constants of type 'u32', but the shader needs 'Push'
            24:56 sema_err_expr_not_const: expression needs a compile-time value
            24:56 sema_note_not_constant: 'stage' is not a compile-time constant (it is a variable)
            """
    expectMessages(source.toString(), expected)
}
