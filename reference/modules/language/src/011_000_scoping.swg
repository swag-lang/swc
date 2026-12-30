#global #[Swag.StrictSafety]
#global private
/**
Scopes determine where a name is visible and when cleanup runs. Namespaces
organize module-level symbols; 'using' publishes a scope's names and 'with'
selects a value; 'defer' schedules work at lexical-scope exit. The leading dot
names a member of whichever subject is nearest, under one law stated at the end
of this chapter.
*/

/**
# Finding a Name

A name is never picked among several candidates by the order of the declarations.

## Names of a Scope

A name is looked up in the scope of the code, then in the scope around, and so on. In each
scope, what is declared comes before what a 'using' lends. When a lent name would hide a
declaration, the two are an error: a name declared around the code, or one that another
file of the module declares while a 'using' of this file lends the same name. Write the
full name of the one you mean. A namespace never counts here, and the functions of a name,
lent or declared, are all candidates of a call.

The functions that a block declares are not joined by those around it: a call that the
arguments would give to an outer function of the same name is an error, even when the local
one accepts them after a conversion.

Two 'using' of one scope that lend the same name for different things are an error too,
except for functions, which are candidates of the same call.

## Members of a Struct

A struct has its own members and those that its 'using' fields lend. Its own members come
first, then the member that crosses the fewest 'using' fields. Two 'using' fields that
reach a member of one name across as many fields are an error: write the field that lends
it, as in '.left.x'.
*/
