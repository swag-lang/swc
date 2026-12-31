#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("app/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("app/src/main.swg", """
        using Core
        const Address = "http://127.0.0.1:%%"

        #main
        {
            discard Format.toString(Address, 8080, "/api")
            discard Format.toString("%", 1, 2)
            discard Format.toString("%{#0} %{#0}", 1)
            discard Format.toString("%{#}", 1)
            discard Format.toString("%{#0garbage}", 1)
            discard Format.toString("%{#0", 1)
            var text: String
            Format.replaceString(ref text, "missing %")
            var buffer: ConcatBuffer
            Format.append(ref buffer, "%{#2}", 1, 2)
            text.appendFormat("%{#7}", 1)
            var builder: StrConv.StringBuilder
            builder.appendFormat("%{#9}", 1)
        }
        """)
    let errors = work.run("sema --module app -bc release")
    for message in ["format leaves the argument at index 0 unused",
                    "format leaves the argument at index 1 unused",
                    "sema_err_format_index",
                    "Format.toString(\"%{#0garbage}\", 1)",
                    "Format.toString(\"%{#0\", 1)",
                    "format needs an argument at index 0",
                    "format needs an argument at index 2",
                    "format needs an argument at index 7",
                    "format needs an argument at index 9"]
    {
        Swag.require(errors.contains(message), errors)
    }

    work.add("app/src/main.swg", """
        using Core

        namespace Local.Format
        {
            func toString(fmt: string, values: ...) { discard fmt, values }
        }

        func forward(values: ...)->String => Format.toString("%", values)

        #main
        {
            Local.Format.toString("%", 1, 2)
            let current = forward("forwarded")
            let ordered = Format.toString("%% %{#1} %{#0} %{#1}", "a", "b")
            Swag.print(current.toString(), " ", ordered.toString(), "\\n")
        }
        """)
    work.require("run --module app -bc release -s", "forwarded % b a b\nexit 0\n")
    work.add("unrelated/module.swg", """
        #run
        {
            let cfg = unwrap Swag.compiler().getBuildCfg()
            cfg.moduleNamespace = "Core"
        }
        """)
    work.add("unrelated/src/main.swg", """
        namespace Format
        {
            func toString(fmt: string, values: ...) { discard fmt, values }
        }
        #main { Format.toString("{}", 42) }
        """)
    work.require("sema --module unrelated -bc release -s", "exit 0\n")
}
