#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Source = """

    #[Swag.NoInline]
    func rounded(x, y, z: f64)->f64 => Swag.mulAdd(x, y, z)

    #[Swag.NoInline]
    func fused(x, y, z: f64)->f64 => Swag.fusedMulAdd(x, y, z)

    #[Swag.NoInline]
    func plain(x, y, z: f64)->f64 => x * y + z

    #main
    {
    // The compiler does not know this value.
    var k = 0_u64
    for i in 3 { k += i }
    let x = 1.0_f64 + cast(f64, k) / 402653184.0
    let y = -1.0_f64 - 1.0 / 67108864.0
    Swag.print(rounded(x, x, y) == 0, " ", fused(x, x, y) == 0, " ", plain(x, x, y) == 0, "\\n")
    }

    """

// A release program can fuse a product and a sum, but `Swag.mulAdd` always rounds twice.
#test
{
    var work: DriverWorkspace
    work.add("m.swg", Source)
    for configuration in ["devmode", "release"]
    {
        let built = work.run(Format.toString("build -f m.swg -od out -bc %", configuration))
        Swag.require(Utf8.contains(cast([..] const u8, built), "exit 0\n"), built.toString())
        let process = expect Env.runProcess(Path.combine(work.directory, "out/m"))
        Swag.require(process.standardOutput() == (configuration == "release" ? "true false false\n" : "true false true\n"), process.standardOutput())
    }
}
