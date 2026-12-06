// Member bit positions are assigned by the finite atom type at compile time.

// Include every member present in either input.
pub fn union<N: u32>(a: uN[N], b: uN[N]) -> uN[N] { a | b }

// Keep only members of a that are absent from b.
pub fn difference<N: u32>(a: uN[N], b: uN[N]) -> uN[N] { a & !b }

// Test for a shared member without allocating a second result set.
pub fn intersects<N: u32>(a: uN[N], b: uN[N]) -> bool { or_reduce(a & b) }

// The zero mask denotes the empty set for every member type.
pub fn is_empty<N: u32>(a: uN[N]) -> bool { !or_reduce(a) }

// Clearing the lowest set bit empties exactly the nonzero singleton masks.
pub fn is_singleton<N: u32>(a: uN[N]) -> bool {
    or_reduce(a) && is_empty(a & (a - uN[N]:1))
}
