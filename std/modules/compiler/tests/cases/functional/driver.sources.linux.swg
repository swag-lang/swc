#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

using Core

#test
{
    var work: DriverWorkspace
    work.add("entry.swg", "#main { Swag.print(\"lexical\\n\") }\n")
    work.add("target/entry.swg", "#main { Swag.print(\"physical\\n\") }\n")
    work.add("target/deep/keep.txt", "")
    work.add("only-at-root.swg", "#main {}\n")

    let link = Path.combine(work.directory, "link")
    Swag.require(not link.isEmpty())
    #[Swag.Trusted("Both paths are zero-terminated and remain live for the symlink call")]
    {
        Swag.require(Linux.symlinkat("target/deep".buffer, Linux.AT_FDCWD, link.storage()) == 0)
    }

    work.require("run -f link/../entry.swg --silent", "physical\nexit 0\n")
    work.require("run -d link/.. --silent", "physical\nexit 0\n")
    let missing = work.run("sema -f link/../only-at-root.swg")
    requirePart(missing, "cmd_err_invalid_file")
}
