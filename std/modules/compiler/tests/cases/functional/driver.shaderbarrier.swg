#global private

using Core

// The inlined helper is diagnosed at the call that one invocation skips. The
// third entry first reaches one barrier together before an early return.
#test
{
    var work: DriverWorkspace
    work.add("bad.swg",
             """
             func sync()
             {
                 Swag.Shader.workgroupBarrier()
             }

             #[Swag.Shader.Compute(8)]
             func conditional()
             {
                 if Swag.Shader.localInvocationId().x == 0
                 {
                     sync()
                 }
             }

             #[Swag.Shader.Compute(4, 2)]
             func returned()
             {
                 if Swag.Shader.globalInvocationId().y == 0
                 {
                     return
                 }
                 Swag.Shader.workgroupBarrier()
             }

             #[Swag.Shader.Compute(4)]
             func third()
             {
                 sync()
                 if Swag.Shader.localInvocationIndex() % 2 == 1
                 {
                     return
                 }
                 sync()
             }

             #[Swag.Shader.Compute(4)]
             func countdown()
             {
                 for _ in Swag.Shader.localInvocationIndex()
                 {
                     sync()
                 }
             }
             """)
    let actual = work.run("sema -f bad.swg")
    for item in ["11:13-14", "22:33-34", "33:9-10", "41:13-14"]
    {
        Swag.require(Utf8.contains(actual, Format.toString("bad.swg:%: error[sema_err_shader_refused]", item).toString()), actual.toString())
    }

    Swag.require(Utf8.contains(actual, "[workgroup=0,0,0 localIndices=0,4 barrier=1]"), actual.toString())
    Swag.require(Utf8.contains(actual, "[workgroup=0,0,0 localIndices=0,1 barrier=2]"), actual.toString())
    Swag.require(Utf8.contains(actual, "4 errors"), actual.toString())
}

// Workgroup-uniform choices, reconvergence, memory-only ordering and equal
// loop counts are valid. A launch-dependent condition is the caller's duty.
#test
{
    var work: DriverWorkspace
    work.add("good.swg",
             """
             struct Push { limit: u32 }
             groupshared var table: [8] u32

             func sync()
             {
                 Swag.Shader.workgroupBarrier()
             }

             #[Swag.Shader.Compute(8)]
             func valid(push: Push)
             {
                 let id = Swag.Shader.localInvocationId().x
                 if Swag.Shader.workgroupId().x != 0
                 {
                     return
                 }
                 if id % 2 == 0 { table[id] = 3 }
                 sync()
                 if id == 0 { Swag.Shader.memoryBarrier(.Workgroup) }
                 if id < 8 { sync() }
                 if push.limit != 0 { sync() }
             }

             #[Swag.Shader.Compute(8)]
             func unknown(push: Push)
             {
                 if Swag.Shader.globalInvocationId().x < push.limit { sync() }
             }

             #[Swag.Shader.Compute(8)]
             func uniform()
             {
                 for _ in 2 { sync() }
                 if Swag.Shader.globalInvocationId().x / 8 == 0 { sync() }
             }

             #[Swag.Shader.Compute]
             func one()
             {
                 if Swag.Shader.localInvocationIndex() == 0 { sync() }
             }
             """)
    let actual = work.run("sema -f good.swg")
    Swag.require(Utf8.contains(actual, "exit 0"), actual.toString())
}
