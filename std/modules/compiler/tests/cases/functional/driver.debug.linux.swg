#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Only `--debug` writes debug information, in every configuration.
#test
{
    var work: DriverWorkspace
    work.add("show.swg", "#main { Swag.print(\"shown\\n\") }\n")
    for configuration in ["devmode", "release-safe", "release"]
    {
        for option, i in ["", " --debug"]
        {
            let output = Format.toString("%-%", configuration, i)
            for system in ["linux", "windows"]
            {
                work.require(Format.toString("build -f show.swg -bc % -od % --os % -s%", configuration, output, system, option), "exit 0\n")
            }

            let bytes = expect File.readAllBytes(Path.combine(work.directory, output, "show"))
            Swag.require(Utf8.contains(bytes.toSlice(), ".debug_") == (i == 1))
            Swag.require(work.has(String.join(output, "/show.pdb")) == (i == 1))
        }
    }
}
