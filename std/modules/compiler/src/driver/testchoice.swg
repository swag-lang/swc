#global #[Swag.StrictSafety]
#global internal

using Core

// Chooses the tests of a program that runs in memory by the arguments that it receives.
//
// The test program that the compiler writes does it alone, in `Tests` of `runtime/runtimesource.swg`: a change there
// is a change here. The choice narrows what the options of the command already left in the program.

private const FileArgument = "swag.test-file="
private const TagArgument  = "swag.test-tag="
private const ListArgument = "swag.test-list"

// Returns whether the arguments of a program ask for the names of its tests, which do not run then.
func listsTests(arguments: *const Array!{String})->bool => arguments.contains(ListArgument)

// Returns whether the arguments of a program choose some of its tests, or ask for their names.
func choosesTests(arguments: *const Array!{String})->bool
{
    for ref argument in arguments
    {
        let text = cast([..] const u8, argument.toString())
        if argument == ListArgument or
           Utf8.startsWith(text, FileArgument) or
           Utf8.startsWith(text, TagArgument)
        {
            return true
        }
    }

    return false
}

// Keeps the entries of the tests that the arguments ask for, and adds the names of the tests to `list` in place of
// all of them when the arguments ask for that. Returns what no test matches, or nothing.
func chooseTests(lowered: *LoweredProgram, sources: [..] const LoweringSource, arguments: *const Array!{String}, list: *String)->String
    where ends lowered.entries
    where ends list.buffer
{
    let entries   = #move lowered.entries
    let isListing = listsTests(arguments)
    var listed: String
    defer
    {
        if isListing
        {
            list.append(listed)
        }
    }

    var hasTests  = false
    var isAny     = false
    for entry in entries
    {
        if entry.kind != .Test
        {
            lowered.entries.add(entry)
            continue
        }

        hasTests = true
        let path = pathOfTest(sources, entry.position)
        if not isAsked(arguments, path, entry.tag)
        {
            continue
        }

        isAny = true
        if isListing
        {
            listed.appendFormat("[swag.test] path=%\n", path)
        }
        else
        {
            lowered.entries.add(entry)
        }
    }

    for ref argument in arguments
    {
        let file = after(argument.toString(), FileArgument)
        if file.count == 0
        {
            continue
        }

        var isFound = false
        for entry in entries where entry.kind == .Test
        {
            isFound = isFound or Utf8.contains(cast([..] const u8, pathOfTest(sources, entry.position)), file)
        }

        if not isFound
        {
            return argument
        }
    }

    return isAny or not hasTests ? String{} : String.from("the tags of the arguments")
}

private func isAsked(arguments: *const Array!{String}, path, tag: string)->bool
{
    var isFiled, isFile, isTagged, isTag: bool
    for ref argument in arguments
    {
        let file   = after(argument.toString(), FileArgument)
        let wanted = after(argument.toString(), TagArgument)
        if file.count
        {
            isFiled = true
            isFile  = isFile or Utf8.contains(cast([..] const u8, path), file)
        }
        else if wanted.count and wanted[0] == '!'
        {
            if wanted[1 until wanted.count] == tag
            {
                return false
            }
        }
        else if wanted.count
        {
            isTagged = true
            isTag    = isTag or wanted == tag
        }
    }

    return (isFile or not isFiled) and (isTag or not isTagged)
}

// Returns what follows a prefix, or nothing.
private func after(text, prefix: string)->string
{
    return Utf8.startsWith(cast([..] const u8, text), prefix) ? text[prefix.count until text.count] : ""
}
