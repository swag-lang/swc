#global private

using Core

private const Source =
    """
        struct Push { count, target: u32 }
        #[Swag.Shader(.Compute), Swag.Workgroup(8, z: 2)]
        func fillAll(push: Push)
        {
            let index = Swag.Gpu.globalInvocationId().x
            Swag.Gpu.buffer!{u32}(0, 2, push.target)[index] = index * push.count
        }

        const Codes = [Swag.shaderOf(fillAll)]
        #main
        {
            let code = Swag.shaderOf(fillAll)
            Swag.require(code == Codes[0] and code.words.count > 20 and code.words[0] == 0x7230203)
            Swag.print(code.name, " ", code.workgroup[0], " ", code.workgroup[1], " ", code.workgroup[2], " ", code.constantSize, "\\n")
        }
    """

// The program holds the code of the shaders that it names, with each engine and each work of the optimizer.
#test
{
    var work: DriverWorkspace
    work.add("s.swg", Source)
    for options in ["-e jit -O 0", "-e jit -O 2", "-e interpreter -O 0", "-e interpreter -O 2"]
    {
        let actual = work.run(Format.toString("run -f s.swg %", options))
        Swag.require(Utf8.contains(actual, "fillAll 8 1 2 8\n") and Utf8.contains(actual, "exit 0"), actual.toString())
    }
}

// A command writes each module in a directory, and what it costs.
#test
{
    var work: DriverWorkspace
    work.add("s.swg", Source)
    let actual = work.run("sema -f s.swg --shaders-dir out/shaders --shader-stats")
    Swag.require(Utf8.contains(actual, "fillAll, 45 instructions, 0 word views, 0 split vectors, 0 exit flags\n"), actual.toString())
    Swag.require(work.has("out/shaders/S.fillAll.spv"))
}

// What a file asserts is about the program that names the shader, and what a shader asserts is about the device.
#test
{
    var work: DriverWorkspace
    work.add("s.swg", Source)
    work.add("t.swg", "#assert(#arch != .SpirV)\n#static if #arch == .SpirV { #error(\"a file for the host\"); }\n")
    let actual = work.run("run -d . -e jit")
    Swag.require(Utf8.contains(actual, "fillAll 8 1 2 8\n") and Utf8.contains(actual, "exit 0"), actual.toString())
}

// What a device refuses is reported where the source asks for it.
#test
{
    var work: DriverWorkspace
    work.add("a.swg", "func climb(depth: u32)->u32 => depth == 0 ? 1_u32 : climb(depth - 1) * depth + climb(depth / 2)\n")
    work.add("b.swg", "struct Push { depth, target: u32 }\n#[Swag.Shader(.Compute)]\nfunc f(push: Push) { Swag.Gpu.buffer!{u32}(0, 2, push.target)[0] = climb(push.depth); }\n")
    work.require("sema -d .", "b.swg:3:73-74: error[sema_err_shader_refused]: a shader cannot have a call to a function that is not known when it is compiled, or that calls itself\n    func f(push: Push) { Swag.Gpu.buffer!{u32}(0, 2, push.target)[0] = climb(push.depth); }\nsema error: 2 files, 91 tokens\ncommand error: sema ., 1 error\nexit 5\n")

    work.add("c.swg", "func other() {}\n#main { discard Swag.shaderOf(other) }\n")
    let actual = work.run("sema -f c.swg")
    Swag.require(Utf8.contains(actual, "c.swg:2:31-36: error[sema_err_shader_not_named]: 'Swag.shaderOf' needs the name of a function that has the attribute 'Swag.Shader'\n"), actual.toString())
}

// A generic function makes a shader for each list of constants that the program names, wherever it does.
#test
{
    var work: DriverWorkspace
    work.add("g.swg",
             """
            struct Push { target: u32 }
            enum Pass { Lit, Shadow }

            #[Swag.Shader(.Compute), Swag.Workgroup(8)]
            func trace!{Count: u32, IsBig: bool, Kind: Pass = .Lit}(push: Push)
            {
                let target = Swag.Gpu.buffer!{u32}(0, 2, push.target)
                #static if IsBig { target[1] = Count; }
                target[0] = Kind == .Shadow ? 5_u32 : Count
            }

            func codeOf!{IsBig: bool}()->*const Swag.ShaderCode => Swag.shaderOf(trace!{4, IsBig})

            #main
            {
                Swag.require(Swag.shaderOf(trace!{4, true}) == codeOf!{true}())
                for code in [codeOf!{false}(), codeOf!{true}(), Swag.shaderOf(trace!{3, false, .Shadow})]
                {
                    Swag.require(code.words[0] == 0x0723_0203 and code.workgroup[0] == 8)
                    Swag.print(code.name, "\\n")
                }
            }
        """)
    let actual = work.run("run -f g.swg -e jit")
    Swag.require(Utf8.contains(actual, "trace!{4, false, 0}\n") and
                 Utf8.contains(actual, "trace!{4, true, 0}\n") and
                 Utf8.contains(actual, "trace!{3, false, 1}\n"),
                 actual.toString())

    work.add("t.swg", "struct P { a: u32 }\n#[Swag.Shader(.Compute)] func f!{T}(p: P) {}\n#main { discard Swag.shaderOf(f!{u32}) }\n")
    let wrong = work.run("sema -f t.swg")
    Swag.require(Utf8.contains(wrong, "a shader cannot have a generic argument that is not a number, a boolean or a value of an enumeration"), wrong.toString())
}

// A variant holds nothing of what its key leaves out.
#test
{
    var work: DriverWorkspace
    work.add("k.swg",
             """
            struct Push { value: #simd [4] f32, target: u32 }
            struct Traits { bits: u32 }
            impl Traits { mtd const has(bit: u32)->bool => .bits & bit != 0; }

            #[Swag.Shader(.Compute)]
            func variant!{Bits: u32}(push: Push)
            {
                let traits = Traits{Bits}
                var result = push.value
                if traits.has(1) { result *= 3; }
                if traits.has(2) { result *= 3; }
                Swag.Gpu.buffer!{#simd [4] f32}(0, 2, push.target)[0] = result
            }

            #[Swag.Shader(.Compute)]
            func alone(push: Push) { Swag.Gpu.buffer!{#simd [4] f32}(0, 2, push.target)[0] = push.value * 3; }

            #main
            {
                let code = Swag.shaderOf(alone)
                Swag.print(Swag.shaderOf(variant!{1}).words.count == code.words.count, " ", Swag.shaderOf(variant!{2}).words.count == code.words.count)
            }
            """)
    let actual = work.run("run -f k.swg")
    Swag.require(Utf8.contains(actual, "true true"), actual.toString())
}

// The host judges what a file says outside of its functions, once: its shaders do not judge it for their own machine.
#test
{
    var work: DriverWorkspace
    work.add("m.swg",
             """
            struct Push { target: u32 }
            #assert(#arch == Swag.TargetArch.X86_64)
            #print("said once\\n")

            #[Swag.Shader(.Compute)]
            func one(push: Push) { Swag.Gpu.buffer!{u32}(0, 2, push.target)[0] = 1; }

            #main { Swag.print(Swag.shaderOf(one).words[0] == 0x0723_0203) }
            """)
    let actual = work.run("run -f m.swg")
    Swag.require(Utf8.contains(actual, "true") and Utf8.indexOf(actual, "said once") == Utf8.lastIndexOf(actual, "said once"), actual.toString())
}
