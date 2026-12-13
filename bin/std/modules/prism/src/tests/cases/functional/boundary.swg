#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Identifiers that only the device layer may name: graphics API modules and their platform glue.
const GraphicsApiNames: [6] string = ["Ogl", "Vulkan", "D3D12", "Wgl", "Glx", "Egl"]

// Returns whether `relative`, a path under `src`, lies in a backend directory `device/<api>/` or
// in the tests, which may name a backend to exercise it.
func mayNameGraphicsApi(relative: string)->bool
{
    if Utf8.startsWith(relative, "tests/") or Utf8.startsWith(relative, "tests\\")
    {
        return true
    }

    if not Utf8.startsWith(relative, "device/") and not Utf8.startsWith(relative, "device\\")
    {
        return false
    }

    var separators = 0
    for i in 0 until relative.count
    {
        if relative[i] == '/' or relative[i] == '\\'
        {
            separators += 1
        }
    }

    return separators >= 2
}

// Returns whether the bytes of `source` from `start` to `end` spell `name`.
func spells(source: string, start, end: u64, name: string)->bool
{
    if end - start != name.count
    {
        return false
    }

    for i in 0 until name.count
    {
        if source[start + i] != name[i]
        {
            return false
        }
    }

    return true
}

// Returns the first graphics API identifier that `source` names outside comments, or an empty
// string. Prose may name an API, as the contract documents how each backend maps it.
func graphicsApiNamed(source: string)->string
{
    var start = 0_u64
    var i     = 0_u64
    while i <= source.count
    {
        if i + 1 < source.count and source[i] == '/' and source[i + 1] == '/'
        {
            while i < source.count and source[i] != '\n'
            {
                i += 1
            }

            start = i + 1
            i     += 1
            continue
        }

        if i < source.count and (Latin1.isLetterOrDigit(source[i]) or source[i] == '_')
        {
            i += 1
            continue
        }

        for name in GraphicsApiNames
        {
            if spells(source, start, i, name)
            {
                return name
            }
        }

        start = i + 1
        i     += 1
    }

    return ""
}

// The checker sees an API module named in portable code, and not a longer identifier that
// contains one.
#test
{
    Swag.require(graphicsApiNamed("using Core, Ogl\nfunc f() {}") == "Ogl")
    Swag.require(graphicsApiNamed("let x = Vulkan.createInstance()") == "Vulkan")
    Swag.require(graphicsApiNamed("let device: VulkanDevice") == "")
    Swag.require(graphicsApiNamed("// Vulkan holds it in a descriptor set.\nlet x = 1") == "")
    Swag.require(graphicsApiNamed("let x = 1 // Ogl\nusing Vulkan") == "Vulkan")
    Swag.require(graphicsApiNamed("") == "")
    Swag.require(mayNameGraphicsApi("device/vulkan/device.swg"))
    Swag.require(mayNameGraphicsApi("tests/cases/integration/drawing.swg"))
    Swag.require(not mayNameGraphicsApi("device/device.swg"))
    Swag.require(not mayNameGraphicsApi("renderer/renderer.swg"))
}

// Only the device layer talks to a graphics API: no portable source of the module names one.
#test
{
    let testRoot   = testSourceRoot()
    let sourceRoot = unwrap Path.directoryName(testRoot)
    var files      = expect Directory.enumerateFiles(sourceRoot, ".swg", recurse: true)
    Swag.require(files.count > 10)
    for file in files
    {
        let relative = cast(string, Swag.makeSlice(file.fullName.buffer + sourceRoot.count + 1, file.fullName.count - sourceRoot.count - 1))
        if mayNameGraphicsApi(relative)
        {
            continue
        }

        let source = expect File.readAllText(file.fullName)
        let named  = graphicsApiNamed(source)
        Swag.require(named == "", Format.toString("% names the graphics API % outside the device layer", relative, named))
    }
}
