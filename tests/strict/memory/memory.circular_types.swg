#global public
#global #[Swag.StrictSafety]
using Core

// Two types that own each other show the same things, whichever is met first.

struct Tree
{
    branch: Own!{Branch}
    name:   string = ""
}

struct Branch
{
    tree: Own!{Tree}
}

func ofTree(name, other: string)->Tree     // swc-expected-error {{strict_err_wrong_result}}
{
    return Tree{name: name.count == other.count ? name : other}
}

func ofBranch(name, other: string)->Branch     // swc-expected-error {{strict_err_wrong_result}}
{
    return Branch{Own!{Tree}.create(Tree{name: name.count == other.count ? name : other})}
}
