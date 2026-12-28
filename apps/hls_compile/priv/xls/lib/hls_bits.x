// Reverse the complete bytes in a word. Pad the low end with a byte so
// that even an empty word converts to a nonempty array, then drop it.
fn reverse_bytes<N: u32>(value: bits[N]) -> bits[N] {
  const_assert!(N % u32:8 == u32:0);
  let bytes = (value ++ u8:0) as u8[N / u32:8 + u32:1];
  (array_rev(bytes) as bits[N + u32:8]) as bits[N]
}

// Erlang writes the low byte of a /little integer first, followed by further
// complete bytes and finally any partial high byte. The first stream bit is the MSB.
pub fn to_stream<N: u32>(value: bits[N]) -> bits[N] {
  let full = N - N % u32:8;
  reverse_bytes(value as bits[N - N % u32:8]) ++ value[full+:bits[N % u32:8]]
}

// Move a trailing partial byte back above the little-endian whole bytes.
pub fn from_stream<N: u32>(value: bits[N]) -> bits[N] {
  let tail = N % u32:8;
  (value as bits[N % u32:8]) ++ reverse_bytes(value[tail+:bits[N - N % u32:8]])
}

// Append padding to a physical bitstring, without extending its numeric value.
pub fn pad<N: u32, W: u32>(value: bits[N]) -> bits[W] {
  from_stream(to_stream(value) ++ zero!<bits[W - N]>())
}

// Pads a value's stream tail to W bits; W must be at least N and defaults to whole words.
pub fn frame_payload<N: u32, W: u32 = {((N + u32:31) / u32:32) * u32:32}>(
    value: bits[N]) -> bits[W] {
  pad<N, W>(value)
}

// Live bitstrings use a one-tuple, with the first stream bit at the MSB.
// This keeps integer and bitstring operations distinct in the DSLX type system.
pub fn length<N: u32>(value: (bits[N],)) -> u32 { N }

// Out-of-range projections are placeholders: the enclosing pattern checks
// length before accepting a match. Widening also makes zero-width inputs legal.
pub fn segment<OFFSET: u32, W: u32, N: u32>(value: (bits[N],)) -> bits[W] {
  let end = if N >= OFFSET + W { OFFSET + W } else { N };
  let shift = N - end;
  ((value.0 as bits[N + W]) >> shift) as bits[W]
}

// Returns the suffix after min(OFFSET, N) stream bits, including an empty suffix.
pub fn tail<OFFSET: u32, N: u32,
    REST: u32 = {N - (if N >= OFFSET { OFFSET } else { N })}>(
    value: (bits[N],)) -> (bits[REST],) {
  const_assert!(REST == N - (if N >= OFFSET { OFFSET } else { N }));
  (value.0 as bits[REST],)
}

// A prebound Erlang variable may have a wider integer type than its segment.
// Compare mathematical values, including signed/unsigned and negative cases.
pub fn same_integer<S: bool, W: u32, T: bool, V: u32>(
    left: xN[S][W], right: xN[T][V]) -> bool {
  (left as sN[W + V + u32:1]) == (right as sN[W + V + u32:1])
}

// Reports exact bitstring equality; differing static lengths are always unequal.
pub fn same_bits<N: u32, M: u32>(left: (bits[N],), right: (bits[M],)) -> bool {
  N == M && (left.0 as bits[N + M]) == (right.0 as bits[N + M])
}

// Covers fixed, empty, signed, and unequal-width bitstring projections.
#[test]
fn fixed_bitstring_projections() {
  assert_eq(segment<u32:3, u32:9>((u16:0xa5c7,)), u9:92);
  assert_eq(tail<u32:8>((u16:0xa5c7,)), (u8:0xc7,));
  assert_eq(tail<u32:16>((u16:0xa5c7,)), (bits[0]:0,));
  assert_eq(length(tail<u32:17>((u16:0xa5c7,))), u32:0);
  assert_eq(segment<u32:0, u32:8>((bits[0]:0,)), u8:0);
  assert_eq(same_integer(s8:-1, u8:255), false);
  assert_eq(same_integer(s32:255, u8:255), true);
  assert_eq(same_bits((u8:1,), (u16:1,)), false);
}

// Check physical byte order independently in each direction, including partial bytes.
#[test]
fn little_endian_stream_order() {
  assert_eq(to_stream(bits[0]:0), bits[0]:0);
  assert_eq(from_stream(bits[0]:0), bits[0]:0);
  assert_eq(from_stream(u7:0x56), u7:0x56);
  assert_eq(to_stream(u8:0xab), u8:0xab);
  assert_eq(to_stream(u16:0x1234), u16:0x3412);
  assert_eq(from_stream(u16:0xabcd), u16:0xcdab);
  assert_eq(to_stream(u20:0xabcde), u20:0xdebca);
  assert_eq(from_stream(u20:0xdebca), u20:0xabcde);
  assert_eq(to_stream(bits[65]:0x1_1234_5678_9abc_def0), u64:0xf0de_bc9a_7856_3412 ++ true);
  assert_eq(from_stream(u64:0xf0de_bc9a_7856_3412 ++ true), bits[65]:0x1_1234_5678_9abc_def0);
}
