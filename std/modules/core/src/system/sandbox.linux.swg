#global if #os == Swag.TargetOs.Linux
#global namespace Env
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Linux startup publishes argv before module initialization, in both JIT and native runs.
internal func findRunArgument(name: string)->struct { found: bool, value: String } => findRunArgumentIn(Swag.args(), name)

// Gives the path that `path` leads to without any link, and returns whether it exists.
private func resolveLinks(path: *const String, result: *String)->bool
{
    #[Swag.Trusted("A String ends with a zero. The system gives a new text that ends with a zero, which this function gives back")]
    {
        let resolved = Linux.realpath(path.storage(), null)
        if not resolved
        {
            return false
        }

        defer Linux.free(resolved)
        deref result = cast(string, cast(cstring, resolved))
        return true
    }
}

// Canonicalize the longest existing prefix with the filesystem, then collapse the missing
// suffix lexically. A link followed by '..' must be resolved before removing that component.
// Failure is an empty result so containment never falls back to an unsafe textual prefix.
internal func absolutePath(path: string)->String
{
    let absolute = catch Path.absolute(path) { return "" }
    let full     = absolute.toString()
    var end      = full.count
    for
    {
        while end > 1 and full[end - 1] == '/'
        {
            end -= 1
        }

        let candidate = String.from(full[until end])
        var result: String
        if resolveLinks(ref candidate, ref result)
        {
            for part in Tokenize.split(full[end to], '/'_u8)
            {
                if part == "."
                {
                    continue
                }

                if part == ".."
                {
                    let parent = String.from(Path.directoryName(result) orelse "/")
                    result = #move parent
                }
                else
                {
                    result = Path.combine(result, part)
                }
            }

            return result
        }

        let error = Linux.errno()
        if error == Linux.EINTR
        {
            continue
        }

        if error != Linux.ENOENT or end == 1
        {
            return ""
        }

        while end > 1 and full[end - 1] != '/'
        {
            end -= 1
        }

        if end > 1
        {
            end -= 1
        }
    }
}
