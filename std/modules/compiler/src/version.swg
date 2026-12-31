#global #[Swag.StrictSafety]
#global internal

// The version of this compiler, which `#swcversion`, `#swcrevision` and `#swcbuildnum` give to a program.
// The build number is the one of the next release: `python tools/tool.py swc published` increments it as soon as a
// release is public, and nothing else changes it.
const CompilerVersion  = 0
const CompilerRevision = 1
const CompilerBuildNum = 1203

// What follows the version for a reader: `-dev`, except for a release, then the commit of the sources and its date.
// `python tools/tool.py swc` gives it.
const CompilerStamp = #gettag("Swag.CompilerStamp", string, "-dev")
