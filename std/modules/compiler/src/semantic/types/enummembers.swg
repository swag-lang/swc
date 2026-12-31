#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

impl TypeTable
{
    // Number of values from which an enum finds them by name in a table.
    private const FirstLargeEnum = 32_u32

    // Puts the values that an enum has so far at the end of [[TypeTable.members]], where the next one goes.
    //
    // Computing a value can declare another enum, whose values come then in between.
    mtd gatherMembers(index: u32)
        where ends .members
    {
        let layout = ref .enums[index]
        let count  = cast(u32, .members.count)
        if layout.firstMember + layout.memberCount == count
        {
            return
        }

        for i in layout.memberCount
        {
            let member = .members[layout.firstMember + i]
            .members.add(member)
        }

        layout.firstMember = count
    }

    // Adds a value to an enum, after [[gatherMembers]].
    mtd addMember(index: u32, member: EnumMember)
        where ends .members
        where ends .named
    {
        let layout = ref .enums[index]
        .members.add(member)
        layout.memberCount += 1
        if layout.memberCount == FirstLargeEnum
        {
            for i in FirstLargeEnum
            {
                .nameMember(index, i)
            }
        }
        else if layout.memberCount > FirstLargeEnum
        {
            .nameMember(index, layout.memberCount - 1)
        }
    }

    // Returns the place in an enum of its first value of this name, or `NoValue`.
    mtd const findMember(index: u32, name: NameId)->u32
    {
        let layout = ref .enums[index]
        if layout.memberCount >= FirstLargeEnum
        {
            let known = .named.tryFind(keyOf(index, name))
            return known ? known.value : NoValue
        }

        for ref member, i in .membersOf(layout) where member.name == name
        {
            return cast(u32, i)
        }

        return NoValue
    }

    private func keyOf(index: u32, name: NameId)->u64 => cast(u64, index) << 32 | name

    private mtd nameMember(index, place: u32)
    {
        let name = .members[.enums[index].firstMember + place].name
        discard .named.add(keyOf(index, name), place, updateValue: false)
    }
}
