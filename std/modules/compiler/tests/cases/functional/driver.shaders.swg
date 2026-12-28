#global private

using Core

private const Source =
    """
        struct Push { count, target: u32 }
        #[Swag.Shader.Compute(8, z: 2)]
        func fillAll(push: Push)
        {
            let index = Swag.Shader.globalInvocationId().x
            Swag.Shader.buffer!{u32}(0, 2, push.target)[index] = index * push.count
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

// A command compiles some shaders alone, without the rest of the program, and describes each one on a line. They have the
// words that the program holds.
#test
{
    var work: DriverWorkspace
    work.add("s.swg", String.join(Source, "\nstruct Cell { value: f32 }\nstruct Wide { cells: u32 }\n#[Swag.Shader.Compute(4)]\nfunc fold!{Size: u32}(push: Wide) { Swag.Shader.buffer!{Cell}(0, 2, push.cells)[Size].value = 1; }\n").toString())
    discard work.run("sema -f s.swg --shaders-dir all")
    let actual = work.run("sema -f s.swg --shaders-dir some --shader S.fillAll --shader fold:3")
    Swag.require(Utf8.contains(actual, "[swag.shader] stage=0 workgroup=8,1,2 constants=8 specialization=0 structures="), actual.toString())
    Swag.require(Utf8.contains(actual, " name=S.fold!{3}\n") and Utf8.contains(actual, "exit 0"), actual.toString())
    let words = [expect File.readAllBytes(Path.combine(work.directory, "all/S.fillAll.spv")), expect File.readAllBytes(Path.combine(work.directory, "some/S.fillAll.spv"))]
    Swag.require(words[0].count > 80 and Slice.equals(words[0].toSlice(), words[1].toSlice()))

    // The program around them is not checked, and a wrong name or list of arguments is refused.
    work.add("w.swg", "#main { let x: u32 = \"no\"; }\nstruct P { a: u32 }\n#[Swag.Shader.Compute]\nfunc one(_: P) {}\n")
    let whole = work.run("sema -f w.swg --shader one")
    Swag.require(Utf8.contains(whole, "constants=4") and Utf8.contains(whole, "exit 0"), whole.toString())
    let wrong = work.run("sema -f w.swg --shader two")
    Swag.require(Utf8.contains(wrong, "the program has no function 'two' with a shader stage attribute") and not Utf8.contains(wrong, "exit 0"), wrong.toString())
    let given = work.run("sema -f w.swg --shader one:x")
    Swag.require(Utf8.contains(given, "argument '--shader' needs an integer for each generic argument, found 'x'"), given.toString())
}

// The program knows the arguments of a shader, and the layout of the structures that it fills for it: another type or another name
// of a field gives another number, whose upper half still names the structure.
#test
{
    var work:  DriverWorkspace
    var found: Array!{String}
    for field in ["value: f32", "value: u32", "other: f32", "value: f32"]
    {
        work.add("l.swg", String.join("struct Cell { ", field, " }\n").toString())
        work.add("m.swg",
                 """
                struct Wide { cells: u32 }

                #[Swag.Shader.Compute]
                func fold!{Size: u32}(push: Wide)
                {
                    let cells = Swag.Shader.buffer!{Cell}(0, 2, push.cells)
                    cells[Size] = cells[0]
                }

                #main
                {
                    let code = Swag.shaderOf(fold!{3})
                    Swag.require(code.arguments.count == 1 and code.arguments[0] == 3 and code.structures.count == 2)
                    Swag.print("wide ", code.structures[0], " cell ", code.structures[1] >> 32, " as ", code.structures[1], ".\\n")
                }
                """)
        let actual = work.run("run -d .")
        Swag.require(Utf8.contains(actual, "exit 0"), actual.toString())
        found.add(actual)
    }

    func upTo(text, mark: string)->string => text[Utf8.indexOf(text, "wide ") until Utf8.indexOf(text, mark)]
    for i in 1 until found.count
    {
        Swag.require(upTo(found[i], " as ") == upTo(found[0], " as "))
        Swag.require((upTo(found[i], ".\n") == upTo(found[0], ".\n")) == (i == 3))
    }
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
    work.add("b.swg", "struct Push { depth, target: u32 }\n#[Swag.Shader.Compute]\nfunc f(push: Push) { Swag.Shader.buffer!{u32}(0, 2, push.target)[0] = climb(push.depth); }\n")
    work.require("sema -d .", "b.swg:3:76-77: error[sema_err_shader_refused]: a shader cannot have a call to a function that is not known when it is compiled, or that calls itself\n    func f(push: Push) { Swag.Shader.buffer!{u32}(0, 2, push.target)[0] = climb(push.depth); }\nsema error: 2 files, 89 tokens\ncommand error: sema ., 1 error\nexit 5\n")

    work.add("c.swg", "func other() {}\n#main { discard Swag.shaderOf(other) }\n")
    let actual = work.run("sema -f c.swg")
    Swag.require(Utf8.contains(actual, "c.swg:2:31-36: error[sema_err_shader_not_named]: 'Swag.shaderOf' needs the name of a function that has a shader stage attribute\n"), actual.toString())
}

// A generic function makes a shader for each list of constants that the program names, wherever it does.
#test
{
    var work: DriverWorkspace
    work.add("g.swg",
             """
            struct Push { target: u32 }
            enum Pass { Lit, Shadow }

            #[Swag.Shader.Compute(8)]
            func trace!{Count: u32, IsBig: bool, Kind: Pass = .Lit}(push: Push)
            {
                let target = Swag.Shader.buffer!{u32}(0, 2, push.target)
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

    work.add("t.swg", "struct P { a: u32 }\n#[Swag.Shader.Compute] func f!{T}(p: P) {}\n#main { discard Swag.shaderOf(f!{u32}) }\n")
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

            #[Swag.Shader.Compute]
            func variant!{Bits: u32}(push: Push)
            {
                let traits = Traits{Bits}
                var result = push.value
                if traits.has(1) { result *= 3; }
                if traits.has(2) { result *= 3; }
                Swag.Shader.buffer!{#simd [4] f32}(0, 2, push.target)[0] = result
            }

            #[Swag.Shader.Compute]
            func alone(push: Push) { Swag.Shader.buffer!{#simd [4] f32}(0, 2, push.target)[0] = push.value * 3; }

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

            #[Swag.Shader.Compute]
            func one(push: Push) { Swag.Shader.buffer!{u32}(0, 2, push.target)[0] = 1; }

            #main { Swag.print(Swag.shaderOf(one).words[0] == 0x0723_0203) }
            """)
    let actual = work.run("run -f m.swg")
    Swag.require(Utf8.contains(actual, "true") and Utf8.indexOf(actual, "said once") == Utf8.lastIndexOf(actual, "said once"), actual.toString())
}

// A structure of the constants of a shader can name a buffer, and an index in it gives the element of the device. The program
// declares the type of the elements after both, so that only the index asks for its fields. The constants stay read-only.
#test
{
    var work: DriverWorkspace
    let source =
        """
        struct Elements!{T} { index: u32 }

        impl Elements
        {
            #[Swag.Inline]
            mtd const opIndexPtr(at: u32)->*T => Swag.Shader.buffer!{T}(0, 2, .index) + at
        }

        struct Push { cells: Elements!{Cell}, count: u32 }

        #[Swag.Shader.Compute]
        func fill(push: Push)
        {
            push.cells[2].kind = push.count
            WRITE
        }

        struct Cell { place: f32, kind: u32 }
        """

    let expected = ["shader ok: ", "sema_err_assign_to_const", "sema_err_assign_to_const"]
    for write, i in ["", "push.count = 1", "push.cells = {1}"]
    {
        var text = String.from(source)
        text.replace("WRITE", write)
        work.add("s.swg", text)
        let actual = work.run("sema -f s.swg --shader-stats")
        Swag.require(Utf8.contains(actual, expected[i]), actual.toString())
    }

    // A function that a program calls still leaves what its parameter shows to its caller.
    work.add("s.swg", "struct View { items: [*] s32 }\nfunc fill(view: View) { view.items[0] = 1; }\n")
    Swag.require(Utf8.contains(work.run("sema -f s.swg"), "sema_err_assign_to_const"))
}

// Resolving the stage uses the declaration in Swag.Shader. An ordinary attribute can share its spelling.
#test
{
    var work: DriverWorkspace
    work.add("short.swg",
             """
             namespace Gpu { const Size = 3_u32 }
             using Swag.Shader, Gpu
             #[Compute(Size, z: 2)]
             func kernel()
             {
                 let index = globalInvocationId().x
                 buffer!{u32}(0, 0, 1)[index] = index
             }
             """)
    let short = work.run("sema -f short.swg --shader kernel")
    Swag.require(Utf8.contains(short, "stage=0 workgroup=3,1,2") and Utf8.contains(short, "exit 0"), short.toString())

    work.add("scoped.swg", "using Swag\n#[Shader.Compute(4)] func kernel() {}\n")
    let scoped = work.run("sema -f scoped.swg --shader kernel")
    Swag.require(Utf8.contains(scoped, "stage=0 workgroup=4,1,1") and Utf8.contains(scoped, "exit 0"), scoped.toString())

    work.add("own.swg", "namespace Other { attr Compute() }\n#[Other.Compute] func square(x: u32)->u32 => x*x\n#main { Swag.require(square(3) == 9) }\n")
    let own = work.run("run -f own.swg")
    Swag.require(Utf8.contains(own, "exit 0"), own.toString())

    work.add("ambiguous.swg", "using Swag.Shader, Other\nnamespace Other { attr Compute() }\n#[Compute] func f() {}\n")
    let ambiguous = work.run("sema -f ambiguous.swg")
    Swag.require(Utf8.contains(ambiguous, "ambiguous attribute name 'Compute'"), ambiguous.toString())

    work.add("old.swg", "#[Swag.Shader(.Vertex)] func f() {}\n")
    let old = work.run("sema -f old.swg")
    Swag.require(Utf8.contains(old, "sema_err_shader_attribute_moved") and Utf8.contains(old, "Swag.Shader.Vertex"), old.toString())

    work.add("twice.swg", "#[Swag.Shader.Vertex, Swag.Shader.Compute] func f() {}\n")
    let twice = work.run("sema -f twice.swg")
    Swag.require(Utf8.contains(twice, "a shader cannot have two stages"), twice.toString())
}
