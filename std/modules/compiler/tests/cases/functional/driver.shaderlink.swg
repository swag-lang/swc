#global private

using Core

const Header =
    """
        alias F32x4 = #simd [4] f32
        struct Push { value: f32 }
        struct Other { value: f32 }
        struct Output
        {
            #[Swag.Shader.Position] pos: F32x4
            #[Swag.Shader.Smooth(3)] uv: f32
            #[Swag.Shader.Flat(4)] extra: u32
        }
        #[Swag.Shader.Vertex]
        func vert!{Id: u32}()->Output
        {
            return {[0, 0, 0, 1], 0.4, Id}
        }
        struct Input { #[Swag.Shader.Linear(3)] renamed: f32 }
        #[Swag.Shader.Fragment]
        func frag(#[Swag.Shader.StageInput] input: Input, push: Push)->F32x4 => [input.renamed, push.value, 0, 1]
        #[Swag.Macro]
        func forward(v, f: #code)->*const Swag.Shader.LinkedStages
        {
            return Swag.Shader.link(v, f)
        }
    """

// An extra vertex output and a renamed fragment input with different interpolation are legal.
#test
{
    let source = String.join(Header, "\n", """
                 #main
                 {
                     let pair = forward(vert!{3}, frag)
                     let typed = Swag.Shader.link!{Push}(vert!{3}, frag)
                     Swag.require(pair.vertex == Swag.Shader.of(vert!{3}))
                     Swag.require(pair.fragment == Swag.Shader.of(frag))
                     Swag.require(typed.vertex == pair.vertex and typed.fragment == pair.fragment)
                     Swag.require(pair.vertex.outputs.count == 2 and pair.fragment.inputs.count == 1)
                     Swag.require(pair.vertex.arguments[0] == 3)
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

// The first pair is equal in byte size but differs in numeric family. Report the original argument.
#test
{
    let source = String.join(Header, "\n", """
                 struct Wrong { #[Swag.Shader.Flat(3)] v: u32 }
                 #[Swag.Shader.Fragment]
                 func integer(#[Swag.Shader.StageInput] input: Wrong)->F32x4 => [cast(f32, input.v), 0, 0, 1]
                 struct Missing { #[Swag.Shader.Smooth(2)] v: f32 }
                 #[Swag.Shader.Fragment]
                 func missing(#[Swag.Shader.StageInput] input: Missing)->F32x4 => [input.v, 0, 0, 1]
                 struct Bad { #[Swag.Shader.PerPrimitive(3)] v: f32 }
                 #[Swag.Shader.Fragment]
                 func primitive(#[Swag.Shader.StageInput] input: Bad)->F32x4 => [input.v, 0, 0, 1]
                 #main
                 {
                     discard forward(vert!{3}, integer)
                     discard Swag.Shader.link(vert!{3}, missing)
                     discard Swag.Shader.link(vert!{3}, primitive)
                 }
                 """)
    let expected =
        """
            34:31 sema_err_shader_link: cannot link fragment input at location 3: incompatible vertex and fragment types
            35:40 sema_err_shader_link: cannot link fragment input at location 2: no matching vertex output
            36:40 sema_err_shader_link: cannot link fragment input at location 3: invalid fragment interpolation
            """
    expectMessages(source.toString(), expected)
}

// Both stages must have the right role. Typed links also check any vertex push declaration.
#test
{
    let source = String.join(Header, "\n", """
                 #[Swag.Shader.Vertex]
                 func constant(push: Other)->Output => {[0, 0, 0, 1], push.value, 0}
                 #main
                 {
                     discard forward(frag, frag)
                     discard forward(vert!{3}, vert!{3})
                     discard Swag.Shader.link!{Other}(vert!{3}, frag)
                     discard Swag.Shader.link!{Push}(constant, frag)
                 }
                 """)
    let expected =
        """
            27:21 sema_err_shader_stage: the binding needs a 'Vertex' shader, but the entry point has stage 'Fragment'
            28:31 sema_err_shader_stage: the binding needs a 'Fragment' shader, but the entry point has stage 'Vertex'
            29:48 sema_err_shader_push_type: the binding gives push constants of type 'Other', but the shader needs 'Push'
            30:37 sema_err_shader_push_type: the binding gives push constants of type 'Push', but the shader needs 'Other'
            """
    expectMessages(source.toString(), expected)
}
