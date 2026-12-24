#global private

using Core

private const Setup = "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.backendKind = .Executable\n}\n"

// The host decides the suffix of the files that a build writes.
private const ProgramSuffix = #os == .Windows ? ".exe" : ""
private const LibrarySuffix = #os == .Windows ? ".dll" : ".so"

private func requirePart(work: *DriverWorkspace, command, part: string, isThere = true, loc = #callerlocation)
{
    let found = work.run(command)
    Swag.require(Utf8.contains(cast([..] const u8, found), part) == isThere, found.toString(), loc)
}

// The tests of a program run in the compiler, then in their own file.
#test
{
    var work: DriverWorkspace
    work.add("t/a.swg", "#test {}\n")
    requirePart(ref work, "test -d t", "jit ok: 1 passed")
    requirePart(ref work, "test -d t", "run ok: native")
    requirePart(ref work, "test -d t --no-test-native", "native", isThere: false)
    requirePart(ref work, "test -d t --no-output", "native", isThere: false)
    requirePart(ref work, "test -d t --no-test-jit", "jit", isThere: false)
    requirePart(ref work, "test -d t --no-test-jit", "run ok: native")
    requirePart(ref work, "test -d t --artifact-kind shared-library", "native", isThere: false)
}

// A program that does not end is stopped.
#test
{
    var work: DriverWorkspace
    work.add("t/a.swg", "#test { for { } }\n")
    requirePart(ref work, "test -d t --no-test-jit --run-timeout 1", "did not finish within 1 seconds")
}

// Each kind of file of a workspace has its place.
#test
{
    var work: DriverWorkspace
    work.add("w/modules/a/module.swg", Setup)
    work.add("w/modules/a/src/a.swg", "#main {}\n#test {}\n")
    requirePart(ref work, "test -w w -bc release", "workspace ok")
    Swag.require(work.has(Format.toString("w/.output/a/test/release/x86_64/a.test%", ProgramSuffix)))
    requirePart(ref work, "build -w w", "workspace ok")
    Swag.require(work.has(Format.toString("w/.output/a/executable/devmode/x86_64/a%", ProgramSuffix)))
    requirePart(ref work, "build -w w --artifact-kind shared-library", "workspace ok")
    Swag.require(work.has(Format.toString("w/.output/a/shared-library/devmode/x86_64/a%", LibrarySuffix)))
}

// A setup and a script can load sources, which import and load as they do.
#test
{
    var work: DriverWorkspace
    work.add("modules/b/module.swg", "")
    work.add("modules/b/src/b.swg", "#global public\nfunc two()->s32 => 2\n")
    work.add("modules/a/module.swg", "#load(\"../../shared/one.swg\")\n")
    work.add("modules/a/src/a.swg", "#main { Swag.print(one(), three(), \"\\n\") }\n")
    work.add("shared/one.swg", "#load(\"three.swg\")\nfunc one()->s32 => 1\n")
    work.add("shared/three.swg", "#import(\"b\")\nfunc three()->s32 => B.two() + 1\n")
    requirePart(ref work, "run -mf modules/a", "13\n")
    work.add("a.swgs", "#load(\"plain.swg\")\n#main { Swag.print(plain(), \"\\n\") }\n")
    work.add("plain.swg", "func plain()->s32 => 5\n")
    work.require("a.swgs", "5\nexit 0\n")
    work.add("b.swgs", "#load(\"none.swg\")\n#main {}\n")
    requirePart(ref work, "b.swgs", "cmd_err_invalid_file")
    work.add("c/x.swg", "#load(\"none.swg\")\n#main {}\n")
    requirePart(ref work, "sema -d c", "sema_err_module_setup_only_directive")
}
