#global #[Swag.StrictSafety]
#global private

using Core

private const Owner = """
    #global #[Swag.StrictSafety]
    #global public
    using Core

    struct Child
    {
        #[Swag.View]
        public callback: maybe func||()
    }
    struct Holder
    {
        #[Swag.View]
        public callback: maybe func||()
        #[Swag.View]
        public other: maybe func||()
        #[Swag.Owns]
        public child: maybe *Child
    }
    impl Holder
    {
        mtd opDrop()
            where ends .child
            where drops Child
        {
            .callback = null
            .other = null
            if let child = .child
            {
                #[Swag.Trusted("The fixture gives the child one owner and releases it once")]
                {
                    Memory.delete(child)
                }
            }
        }

        mtd publish()
            where .child keeps .callback
        {
            let child = unwrap .child
            child.callback = .callback
        }
        mtd replace()
            where .callback keeps .other
            where .child keeps .callback
        {
            .callback = .other
            let child = unwrap .child
            child.callback = .callback
        }
    }
    """

private const Live = """
    #global #[Swag.StrictSafety]
    using Core, Mm

    #main
    {
        var name = String.from("stable")
        var holder: Holder
        holder.child = Memory.new!{Child}()
        holder.other = func|ref name|() { discard name.length }
        holder.replace()
        let child = holder.child
        child.callback!()
    }
    """

private const Ended = """
    #global #[Swag.StrictSafety]
    using Core, Mm

    #main
    {
        var holder: Holder
        holder.child = Memory.new!{Child}()
        scope
        {
            var name = String.from("temporary")
            holder.other = func|ref name|() { discard name.length }
            holder.replace()
            holder.callback = null
            holder.other = null
        }
        let child = holder.child
        child.callback!()
    }
    """

// The imported signature keeps the original capture: it accepts a live one and rejects one that ended.
#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.addPair(Owner, Live)
    let live = work.run("sema -w w -m use -bc release")
    requireNoPart(live, "error[")
    requirePart(live, "exit 0\n")

    work.add("w/modules/use/src/u.swg", Ended)
    let ended = work.run("sema -w w -m use -bc release")
    requirePart(ended, "error[strict_err_ended_view]")
    requirePart(ended, "exit 5\n")
}
