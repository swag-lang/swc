#global private

// The note of a candidate names what the error of the candidate is about.
func pick!{T}(count = 1_u32)->u32 => count
func pick!{T}(a, b: T)->u32       => #sizeof(T) + (a == b ? 1 : 0)

#test
{
    // swc-expected-note@+1 {{candidate 'pick' stops here: unknown name 'Missing'}}
    discard pick!{Missing}()     // swc-expected-error {{no overload of 'pick' accepts the supplied arguments}}
}
