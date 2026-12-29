# Compile shaders

Prism contains `swc` and compiles each stage from Swag to SPIR-V 1.6 for Vulkan 1.3. It loads no library, starts no
process and reads no file, and several threads compile at once.

- [[Gpu.ShaderTextSource]] is the text of one stage. Its first line names the function and the bits of its generic
  arguments, so each variant is a text of its own. The [device contract](../../gpu/help/01-device-contract.md) gives its form.
- [[Prism.ShaderCache]] compiles a source, or finds its SPIR-V in the tiers of cooked shaders.
- [[Gpu.Vulkan.Shader.Reflection.parse]] reads the SPIR-V words of one stage, and [[Gpu.Vulkan.Shader.Layout.merge]]
  combines the stages of a pipeline into its descriptor sets and push-constant range.

```swag
let words  = try cache.load(source)
let stage  = try Vulkan.Shader.Reflection.parse(words.toSlice())
let layout = try Vulkan.Shader.Layout.merge([stage])
```

Compilation and parsing report malformed input through `fail`; the message of a
[[Gpu.Vulkan.Shader.CompileError]] names the file and the line.

## Edit the shaders of Prism while a program runs

A program embeds the text of its shaders. While you write them, ask a view to follow their files, and it draws with each
one as soon as you save it, without a build or a restart:

```text
prism.view.shaderReload.start
```

This command of [[Prism.ViewCommands]] works in the Lens, from a tool, and in a program as [[Prism.View.watchShaders]]. It follows
the files `src/**/shaders/*.swg` of the module that the program was built from. For other sources, such as those of
another checkout, name the folder of the module:

```text
prism.view.shaderReload.start folder: std/modules/prism
```

`prism.view.shaderReload.stop` ends it, and the view keeps the shaders that it has. All the views of one device follow the
files together. [[Prism.VulkanDevice.watchShaders]] does the same for a device without a view.

- A save compiles the pipelines that hold the file, all the variants of a shader together, on the threads that build pipelines.
  Frames go on with the former ones, and each new one replaces them at the start of a submission. A program that draws
  only on demand shows them with the next frames that it draws.
- A mistake leaves the image as it was. The next frame of a [[Prism.View]] shows its message over the image, among the
  warnings, until a save corrects it. The console prints it whole, with the path, the line and the column, once per save,
  after `prism shader reload:`.
- The files win over the program: one that was edited since the program was built is used from the start.
- The program keeps what it was built with. Another size of the push constants or of the groups, another vertex attribute, or a
  resource that is not a table is refused, with a message that asks to rebuild the program. A structure whose fields changed is
  pointed out, but not refused, because only you know whether the renderer fills it. New entry points and new
  arguments of a generic one need a build too.
- The shaders compiled this way go to no tier of cooked shaders, so neither a baked set nor a shared one can hold them.

[[Prism.VulkanDevice.shaderReload]] and [[Prism.View.shaderReload]] report the state, and so does the command
`prism.view.shaderReload` of [[Prism.ViewCommands]]. Its argument `rescan: true` reads the files at once, for a folder
whose changes the system does not report, such as one on a network volume.
