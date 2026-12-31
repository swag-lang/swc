#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    var work: DriverWorkspace
    work.add("binding.swg",
             """
             struct Push { left, right: u32 }
             struct Reordered { right, left: u32 }

             #[Swag.Shader.Compute]
             func entry!{Count: u32}(_: Push) {}

             #main
             {
                 let checked = Swag.shaderOf(entry!{3}, Push)
                 Swag.require(checked == Swag.shaderOf(entry!{3}))
             }
             """)

    let accepted = work.run("run -f binding.swg")
    requirePart(accepted, "exit 0")

    work.add("bad.swg",
             """
             struct Push { left, right: u32 }
             struct Reordered { right, left: u32 }

             #[Swag.Shader.Compute]
             func entry(_: Push) {}

             #main
             {
                 discard Swag.shaderOf(entry, Reordered)
             }
             """)

    let refused = work.run("sema -f bad.swg")
    requirePart(refused, "sema_err_shader_push_type")
    requirePart(refused, "'Reordered'")
    requirePart(refused, "'Push'")
}
