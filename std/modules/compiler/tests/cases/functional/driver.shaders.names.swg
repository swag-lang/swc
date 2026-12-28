#global private

using Core

// The Gpu module and shader intrinsics can both lend names to the same source.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/gpu/module.swg", "")
    work.add("w/modules/gpu/src/marker.swg", "public const HostMarker = 17_u32\n")
    work.add("w/modules/app/module.swg",
             """
                 #import("gpu")
                 #run
                 {
                     let cfg = unwrap Swag.compiler().getBuildCfg()
                     cfg.backendKind = .Executable
                 }
                 """)
    work.add("w/modules/app/src/main.swg",
             """
                 using Gpu, Swag.Shader

                 struct Push { target: u32 }

                 #[Swag.Shader.Compute(8, z: 2)]
                 func fill(push: Push)
                 {
                     let index = globalInvocationId().x
                     Swag.Shader.buffer!{u32}(0, 2, push.target)[index] = index
                 }

                 #main
                 {
                     let code = Swag.Shader.of!{Push, .Compute}(fill)
                     Swag.require(HostMarker == Gpu.HostMarker)
                     Swag.require(ImageFormat.Rgba8 == Swag.Shader.ImageFormat.Rgba8)
                     Swag.require(code.stage == .Compute and code.constantSize == 4)
                     Swag.require(code.workgroup[0] == 8 and code.workgroup[1] == 1 and code.workgroup[2] == 2)
                     Swag.require(code.words.count > 5 and code.words[0] == 0x0723_0203)
                 }
                 """)
    let actual = work.run("run -w w -m app")
    Swag.require(Utf8.contains(actual, "run ok: jit\n") and Utf8.contains(actual, "exit 0\n"), actual.toString())

    work.add("w/modules/gpu/src/marker.swg",
             """
                 public const HostMarker = 17_u32
                 public enum ImageFormat { Rgba8 }
                 """)
    let refused = work.run("sema -w w -m app")
    let message = "error[sema_err_ambiguous_symbol]: ambiguous enum name 'ImageFormat'"
    Swag.require(Utf8.contains(refused, message), refused.toString())
}

// An attribute and a namespace declared with the same name conflict in one scope.
#test
{
    expectMessages("""
                       namespace Stages
                       {
                           attr Shader()
                           namespace Shader {}
                       }
                       """,
                   """
                       4:15 sema_err_already_defined: 'Shader' is already defined in this scope
                       3:10 sema_note_other_definition: previous definition of 'Shader' is here
                       """)
}
