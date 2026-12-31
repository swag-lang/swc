#global #[Swag.StrictSafety]
#global private

using Core

const FallbackError = "sema_err_switch_extensible_needs_default"

const Provider = #raw """

    #[Swag.Extensible]
    public enum State: u8 { % }
    public func current()->State => .%

    """

const LocalSwitch = #raw """

    func code(value: State)->s32
    {
        switch value
        {
        case .Idle: return 0
        case .Ready: return 1
    %
        }
    }

    """

const Consumer = #raw """

    func code(value: Provider.State)->s32
    {
        switch% value
        {
        case .Idle: return 0
        case .Ready: return 1
    %
        }
    }

    #main { Swag.print(code(Provider.current()), "\n") }

    """

#test
{
    var work: DriverWorkspace
    work.add("w/modules/provider/module.swg", "#run\n{\n    let cfg = unwrap Swag.compiler().getBuildCfg()\n    cfg.moduleNamespace = \"Provider\"\n}\n")
    work.add("w/modules/provider/src/state.swg", Format.toString(Provider, "Idle, Ready", "Ready"))
    work.add("w/modules/provider/src/code.swg", Format.toString(LocalSwitch, ""))
    work.add("w/modules/app/module.swg", "#import(\"provider\")\n")
    work.add("w/modules/app/src/main.swg", Format.toString(Consumer, "", "        default: return -1"))
    work.require("run -w w -m app -bc release -s", "1\nexit 0\n")

    work.add("w/modules/provider/src/state.swg", Format.toString(Provider, "Idle, Ready, Later", "Later"))
    let outdated = work.run("sema -w w -m provider -bc release")
    Swag.require(outdated.contains("sema_err_switch_complete_enum_not_exhaustive") and
                 outdated.contains("State.Later"), outdated)
    work.add("w/modules/provider/src/code.swg", Format.toString(LocalSwitch, "        case .Later: return 2"))
    work.require("sema -w w -m provider -bc release -s", "exit 0\n")
    work.require("run -w w -m app -bc release -s", "-1\nexit 0\n")

    // API export preserves the attribute, even when just one exported source is imported.
    work.require("sema --module w/modules/provider --export-api-dir api -bc release -s", "exit 0\n")
    let api = work.text("api/src/state.swg")
    Swag.require(api.contains("#[Swag.Extensible]"), api)
    for modifier in ["", " #complete"]
    {
        work.add("w/modules/app/src/main.swg", Format.toString(Consumer, modifier, ""))
        let source = work.run("sema -w w -m app -bc release")
        Swag.require(source.contains(FallbackError), source)
        let imported = work.run("sema -f w/modules/app/src/main.swg --import-api-file api/src/state.swg -bc release")
        Swag.require(imported.contains(FallbackError), imported)
    }

    work.add("static-consumer.swg", "#static switch Provider.State.Ready { case .Ready: const Ready = true }\n")
    let staticSwitch = work.run("sema -f static-consumer.swg --import-api-file api/src/state.swg -bc release")
    Swag.require(staticSwitch.contains(FallbackError), staticSwitch)
}
