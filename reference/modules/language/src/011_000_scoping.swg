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

## Members of a Struct

A struct has its own members and those that its 'using' fields lend. Its own members come
first, then the member that crosses the fewest 'using' fields. Two 'using' fields that
reach a member of one name across as many fields are an error: write the field that lends
it, as in '.left.x'.
*/
