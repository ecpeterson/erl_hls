# Numeric values, conversion, and arithmetic

The host representation and the wire representation have different jobs. ERTS keeps integers as arbitrary-precision integers and floating-point values as binary64 floats. A wire descriptor chooses a finite representation. We keep those ordinary ERTS values and make conversion boundaries explicit rather than introduce a separate live representation for every width.

## The codec laws

For a descriptor `T`, let `P_T` be `hls_type:pack(Value, T)` and let `U_T` unpack exactly that payload, omitting the empty remainder. Define `Q_T = U_T ∘ P_T`. Every successful pack must satisfy:

```text
U_T(P_T(Value)) is defined and consumes the complete payload.
Q_T(Q_T(Value)) =:= Q_T(Value)
P_T(Q_T(Value)) =:= P_T(Value)
```

Successful packing also returns a bitstring whose bit width equals `hls_type:width(T)`. Custom providers must obey the same laws; `hls_type:pack/2` checks bitstring shape and width, while provider implementations and tests establish the normalization laws. It does not invoke arbitrary providers twice on every ordinary pack.

The laws permit normalization, but do not specify which normalization is appropriate. Wrapping, rounding, and saturation can all be idempotent; even returning a constant could satisfy idempotence. The descriptor's documented policy supplies the missing meaning:

| Type | Accepted packing policy | Explicit alternatives |
| --- | --- | --- |
| `hls_nums:u8/u16/u32/u64/uN` | Preserve integers in the unsigned range; reject overflow and negative values. | `hls_nums:wrap(T, Value)` reduces modulo `2^Width`. |
| `hls_nums:s8/s16/s32/s64/sN` | Preserve integers in the signed range; reject overflow. | `hls_nums:wrap(T, Value)` reduces modulo `2^Width`, then interprets the sign bit. |
| `hls_serial:counter(Width)` | Reduce integers modulo `2^Width`, including negative values. | `wrap/2` normalizes explicitly; `pack_exact/2` rejects any change. [Temporal ordering](serial-counters.md) requires a half-range bound. |
| `hls_fixed:signed(Width, FractionBits)` | Preserve in-range raw scaled integers; reject overflow. | `hls_fixed:wrap/2` wraps the raw integer; `saturate/2` clamps it. Neither changes the fractional scale. |
| `hls_nums:float16/float32` | Round to IEEE binary16/binary32, including ties to even and gradual underflow; reject results that encode infinity. | `hls_type:normalize/2` exposes the rounded host value; `pack_exact/2` rejects any change to the original term. |
| `hls_nums:float64` | Preserve finite binary64 floats, including signed zero and subnormals. Integer inputs undergo ERTS's integer-to-binary64 conversion. | `pack_exact/2` rejects integer-to-float coercion as well as any other term change. |

All float codecs continue to accept integer inputs through the VM's binary64 conversion before encoding. This can lose integer precision before narrowing, and excessively large integers are rejected. For example, normalizing `(1 bsl 53) + 1` as `float64` produces `9007199254740992.0`. Use `pack_exact/2` when coercion is unwanted. Bignum storage itself is never a reason to reject an integer: an in-range `u64` or `uN(96)` value remains valid regardless of how ERTS stores it.

Fixed-size lists and vectors require exact lengths, and generated record packers require the declared record tag and arity. Numeric normalization does not permit deleting, adding, or padding fields or elements. Nested providers are checked individually, so one short element cannot be compensated by an oversized neighbor.

## Fixed-width integer bit operations

`hls_nums:all_ones(Type)` produces an all-ones value of the given integer type. For instance it returns 511 for `uN(9)` and −1 for `s8()`. `hls_nums:xor_reduce(Type, Value)` returns the parity of the low bits selected by the type's width. It accepts negative or oversized integers using the same low-bit convention as `wrap/2`. The compiler emits the DSLX all-ones and XOR reduction primitives.

## Logical values and wire padding

`hls_nums:uN(N)` and `hls_nums:sN(N)` support every positive integer `N` and occupy exactly `N` bits. `hls_bool:bool()` uses ordinary `false`/`true` host values and occupies one bit. Signed widths include the sign bit: `sN(1)` has just `-1` and `0`. Packing checks the declared range, and signed integers use two’s complement. `hls_type:pack/2`, `pack_exact/2`, and generated record packers return bitstrings, which are binaries when their total width is byte-aligned.

`hls_type:value_width(T)` reports logical XLS bits; `hls_type:width(T)` reports serialized bits. They agree for dense numeric and Boolean types. `hls_bits:padded(Type, Width)` explicitly reserves a larger wire slot without changing the host value or XLS type. Its trailing padding bits are zero on packing and ignored on decoding, including for signed values. For example:

```erlang
<<7:3>> = hls_type:pack(7, hls_nums:uN(3)).
<<7:3>> = hls_type:pack(-1, hls_nums:sN(3)).
<<1:1>> = hls_type:pack(true, hls_bool:bool()).
<<7:3, 0:5>> = hls_type:pack(-1, hls_bits:padded(hls_nums:sN(3), 8)).
{-1, <<>>} = hls_type:unpack(<<255>>, hls_bits:padded(hls_nums:sN(3), 8)).
0 = hls_nums:wrap(hls_nums:uN(3), 7 + 1).
```

Each scalar uses Erlang’s little-endian bit syntax. Record fields are concatenated in declaration order, and collections concatenate elements in reverse order, recursively. Unpacking consumes a physical prefix and returns the untouched suffix. Thus ordinary Erlang bitstring concatenation and pattern matching compose values without numeric shifts or bit reversal on the CPU. These rules preserve byte-aligned wire encodings. A vector of vectors `[[-16, 15], [-1, 1]]` at `vector(vector(sN(5), 2), 2)` occupies 20 bits and packs as `<<1:5, -1:5, 15:5, -16:5>>`. Explicitly padded elements retain their individual slots.

Generated DSLX codecs use the static [`hls_bits.x`](../apps/hls_compile/priv/xls/lib/hls_bits.x) helpers to convert between packed little-endian integers and physical stream order, so fields can be sliced and composed across byte boundaries. The permutations depend only on type widths and optimize to wiring. The RTL regression asserts that the permutation/padding probe contains no logic cells.

A record with fields `bool`, `uN(3)`, and `sN(9)` occupies 13 bits. Values `true`, `7`, and `−129` pack as `<<1:1, 7:3, -129:9/little>>`. Its generated `pack_width/1` returns 13. At the application-frame boundary, the host proxy, topology startup packer, and XLS transport append zeros to round the complete payload up to 32-bit words: this example transmits `<<247, 248, 0, 0>>`. Decoders ignore these final padding bits; missing or extra words still violate the message schema. The [selected actor frame capacity](toolchain.md#ordinary-actor-frames) bounds the complete packed payload: the default three words allow 96 bits, while a build may select another capacity. Actor state and intermediate records remain dense rather than receiving transport padding.

Boolean fields support ordinary expressions, record patterns, and guards, including a bound Boolean variable or record field used directly as a guard. Numeric `0`/`1` are not Boolean host values. XLS requires Boolean guard types. `hls_type:as/2` remains an ERTS identity and must not be used to convert a Boolean into a numeric host value; use a `case` at that boundary.

Providers may export `value_width/2`; omission means logical and serialized widths are equal. Provider codecs return exactly their declared number of bits. Compiler-capable providers supply `dslx_codec/2` through the [xls_type extension contract](type-providers.md) and compose both conversion directions; host dispatch remains in `hls_type`. Collection codecs map each element, including nested arrays that XLS cannot directly bit-cast. A provider’s padding and domain policy belongs to its contract; no universal enum validation is inserted into generated decoders. A custom enumeration provider must specify whether its codec rejects unused encodings or leaves them for application guards to reject.

Small types do not change BEAM arithmetic: `wrap/2` normalizes at the logical width, and `hls_vec:dot/3` widens to the accumulator’s logical width. Signed extension, saturation, comparison, and division follow the arithmetic agreement rules below. Changing field types changes state layouts; regenerate RTL and matching host/debug metadata together.

`bash tools/test_logical_types.sh XLS_ROOT` checks dense and explicitly padded scalar/nested vectors against the XLS interpreter/JIT and generated RTL. It replays a BEAM-derived service scenario at three pipeline schedules, covering initialization, Boolean guards, wrapping, nested updates, unaligned float/fixed fields, casts, noncanonical final-word padding, transaction-ID wrap, and backpressure. Dedicated actor topologies check dense startup payloads, egress and reset against BEAM. Integer division/remainder and shift suites also cover non-byte widths and one-bit signed values.

## Record values

Typed fields may contain an acyclic record declared in the same include-expanded module, including inside fixed-size lists or vectors:

```erlang
-record(point, {x = hls_type:zero() :: hls_nums:u16(),
                y = hls_type:zero() :: hls_nums:u16()}).
-record(sample, {position = hls_type:zero() :: #point{}}).
```

Each field uses `hls_type:zero()`; the default recursively initializes nested fields. Packing checks every record tag, arity and field value, concatenating field codecs without a nested tag or extra padding. Unpacking restores the Erlang record tuples. Nested records support construction, access, updates, patterns and concrete helper arguments/results. They compile to ordinary DSLX structs. The outer actor data/message ABI and wire selector numbering are unchanged.

Record types are nominal: equal field layouts do not make different record names interchangeable. Pattern matching currently requires the statically declared record name; mixed-record alternatives that could fall through on ERTS are rejected by the compiler or XLS typechecker. Host-only records outside the reachable hardware code retain ordinary Erlang types and defaults.

Nested record names must be internal: an actor's data, message or reduction-accumulator record cannot also serve as a nested value. Recursive layouts and refined record type annotations such as `#point{x :: Type}` are rejected. Local type aliases remain outside the supported field-type subset. `bash tools/test_helpers.sh XLS_ROOT` checks dense nested codecs and normal actor transitions against BEAM, XLS interpretation/JIT and generated RTL, including direct-actor output backpressure and rejection of mismatched record patterns.

## Checked collection access

`hls_lists:nth/2`, `hls_lists:set/3`, and their `hls_vec` counterparts use one-based indices in `1..Size`. Invalid indices raise `badarg` on BEAM and produce a source-located `badarg` failure in XLS. Reads do not clamp to the last element, and updates do not silently ignore an invalid index.

`hls_lists:array_slice(Descriptor, Values, Start, Length)` returns exactly `Length` elements. Its length must be a positive compile-time constant for XLS; its start may be dynamic. `hls_lists:sublist(Descriptor, Values, Start, Count)` permits a dynamic count and appends zero elements after the selected range to retain the descriptor's full size. Both require `Values` to have the declared type/size, `1 =< Start =< Size + 1`, and `0 =< Count =< Size + 1 - Start`. A zero-count range may start just past the end; a nonempty overrun fails instead of truncating or padding missing input. Empty collections and zero-length `array_slice` results remain supported on BEAM, but their XLS translation reports `empty_xls_collection`: XLS's IR does not support empty array values. A zero-count `sublist` of a nonempty collection is supported on both targets because its result retains the original size.

The static [`hls_lists.x`](../apps/hls_compile/priv/xls/lib/hls_lists.x) implementation accepts signed or unsigned indices and counts at their inferred integer widths, including values wider than 32 bits. It checks bounds before narrowing an index for the array primitive. Negative or oversized values cannot become valid by truncation. As with other arithmetic, an index expression may already have wrapped before reaching this API; widen its operands or use an overflow-free expression when mathematical bounds are intended. For example, after checking `0 < Count =< Size`, compare `Start =< Size - Count` for a zero-based range instead of adding `Start + Count` in a narrow type. `regsvc` uses this form for bulk reads.

The existing failure carrier preserves the first selected error, suppresses failed results/effects, and rejects a failing constant initializer. Unselected branches remain harmless. GS proxies decode the new reason as `{error, {remote_error, badarg}}`; actor debug queries retain the source file and line, including calls inside included helpers. This adds no new recovery or exception-catching mechanism. Checks for constant in-range accesses can be eliminated during XLS optimization; dynamic checks can add comparison and selection logic.

`bash tools/test_collections.sh XLS_ROOT` compares lowered Erlang calls with BEAM, the DSLX interpreter/JIT, and optimized RTL. It exhausts all eight-bit start/count pairs for signed and unsigned indices and samples 32/64-bit boundaries, including values that would truncate to a valid 32-bit index. Existing control-failure and actor-debug regressions cover selected/skipped failures, first-error order, invalid initializers, stalled replies, and public source-location queries. The float collection regressions exercise structured and nested elements.

## Using explicit conversions

```erlang
Half = hls_nums:float16(),
Rounded = hls_type:normalize(Half, 0.1), % 0.0999755859375, still a BEAM float
Bytes = hls_type:pack(Rounded, Half),
Bytes = hls_type:pack(0.1, Half),
Bytes = hls_type:pack_exact(Rounded, Half).
% hls_type:pack_exact(0.1, Half) raises {inexact_packing, Half}.
```

`normalize(T, Value)` implements `Q_T` and works through composed types, including lists and vectors. `pack_exact(Value, T)` compares the unpacked value to the original Erlang term with exact equality; it rejects `1` becoming `1.0`, even though those are numerically equal. Both are host-only APIs. Translation reports a `host_only_type_operation` error rather than pretending that a DSLX cast supplies the same checks.

```erlang
Word = hls_nums:u8(),
0 = hls_nums:wrap(Word, 256),
255 = hls_nums:wrap(Word, -1),
-128 = hls_nums:wrap(hls_nums:s8(), 128),
<<0>> = hls_type:pack(hls_nums:wrap(Word, 256), Word).
% hls_type:pack(256, Word) raises badarg.

Fixed = hls_fixed:signed(16, 8),
256 = hls_fixed:wrap(Fixed, 65536 + 256), % 1.0 in this format
32767 = hls_fixed:saturate(Fixed, 32768),
-32768 = hls_fixed:wrap(Fixed, 32768).
```

Both numeric `wrap/2` operations translate to XLS integer casts. Untyped static integer expressions are evaluated and normalized before emitting a typed constant. For expressions involving already typed values, the source expression must already have enough width to represent the intended intermediate value: wrapping an expression cannot recover bits lost while evaluating it. `hls_type:as/2` remains a host identity/type ascription, so it must not be used to request wrapping on ERTS.

Packing an invalid integer, malformed collection, or overflowing float raises `badarg`. Provider binary contract violations identify the descriptor and, for width mismatches, expected and actual widths. Nonfinite wire encodings are outside the float codecs' accepted domain and fail to match during unpacking. Existing process-level exception behavior remains in effect; these APIs do not add a recovery protocol for a failed hardware proxy.

## Finite floats and exceptional encodings

Binary16 encoding rounds directly from binary64 bits, and decoding reconstructs the exact binary64 value. This small wire codec avoids OTP 28.0.2's fallback conversion defects, which the Linux CI exposed: decoding and repacking the subnormal pattern `0x0002` produced `0x0001`, and a binary64 value just above a binary16 rounding tie could round down. The native half-float path on Apple Silicon passed those same tests. Binary32/binary64 continue to use the VM codecs. The wire codec is independent of the explicit arithmetic operations below; both use ordinary BEAM floats as live values.

[ERTS uses binary64 live floats and does not support live infinity or NaN](https://www.erlang.org/docs/28/system/data_types.html#float). Its bit syntax can nevertheless produce narrow infinity when a finite input overflows: encoding `65520.0` as binary16 produces the infinity pattern. The codecs reject that result so a successful pack is always decodable.

Rounding to the largest finite value remains valid: binary16 packing accepts `65519.0` and normalizes it to `65504.0`. Underflow to signed zero is also valid. Both signed zeros and finite subnormals retain their wire bits. Applications that require exact values can select `pack_exact/2`; applications that require infinity/NaN payloads need an explicit bit-level representation instead of an ERTS float.

## Arithmetic is a separate contract

The codec laws do not imply that arbitrary ERTS and XLS computations agree. For addition, subtraction, and multiplication at a common modular integer width, reducing arbitrary-precision intermediates at the end gives the same residue as reducing after each operation. This follows from the ring homomorphism from integers to integers modulo `2^Width`.

Division, comparisons, and right shifts generally do not preserve that equivalence. With `X = 255`, `(X + 1) div 2` produces `128` on ERTS and `0` with `u8` intermediate arithmetic. Both the original input and the ERTS result fit `u8`, so even checked boundary packing cannot detect the disagreement. Applying `wrap(Word, X + 1)` before division explicitly selects the modular intermediate on ERTS too.

Floating-point rounding also depends on its schedule. Binary64 evaluation of `(16777216.0 + 1.0) - 16777216.0` produces `1.0`. Binary32 addition followed by binary32 subtraction produces `0.0`. All inputs are exactly representable in binary32. Rounding each operation therefore differs from rounding only the final output. Cancellation can magnify small local discrepancies, and a comparison can turn them into different actor messages.

XLS's [floating-point add/subtract and multiply](https://google.github.io/xls/floating_point/#apfloataddsub) also flush subnormal inputs and outputs to zero and do not report exception flags. That differs from the finite subnormal encodings supported by our codecs. Selecting `float64` does not by itself eliminate this difference. Nor is evaluating every operation in binary64 and then narrowing a universal exact emulator: double rounding and operations such as fused multiply-add need their own treatment.

### Static integer expressions

Before assigning XLS widths, the compiler evaluates integer and character literals, unary `+`, `-`, and `bnot`, and binary `+`, `-`, `*`, `div`, `rem`, `band`, `bor`, `bxor`, `bsl`, and `bsr` when their operands are untyped constants. Straight-line source aliases retain these values and can be used inside nested branches; branch joins do not infer new constant aliases. Helper signatures and record fields check the final mathematical result against their declared type; they do not narrow its intermediate constants. For example, `hls_type:as(hls_nums:s32(), -(1 bsl 15))` produces −32768, and `(1 bsl 8) - 1` fits a declared `u8` result even though its intermediate 256 does not.

Calls, explicit casts/wrapping, and runtime values end this static evaluation. Their arithmetic retains XLS's existing fixed-width rules; casting a computed result cannot restore lost bits. This is source constant evaluation, not a symbolic simplifier: `0 * (1 div 0)` still fails, and a constant zero divisor still rejects its guard or selects a body `badarith`. Compile-time bignum resource exhaustion is outside this contract, as with static shifts.

### Fixed-point rounding in DSLX companions

`hls_fixed::round_ratio<D>(n)` divides a signed raw integer by a positive constant, rounding to nearest with ties away from zero. `round_ratio_chunked<D, LEFT, RIGHT>(n)` has the same numerical contract and exposes smaller partial products to XLS scheduling. Positive limb widths select a hardware decomposition; they do not reduce precision or prescribe register placement, latency, or a faster clock. Application companions may select limb widths for their arithmetic; the compiler numeric contract does not select a decoder recurrence.

### Integer comparisons

`<`, `=<`, `>`, `>=`, `=:=`, and `=/=` compare mathematical integer values across widths and signedness when the source identifies both operands as integers. For example, signed `-1` is less than unsigned `255` and is unequal to it, even though both have the same eight-bit pattern. Literal comparison bounds retain their own sufficient width: `A < 256` does not narrow `256` to `A`'s type.

Integer evidence comes from numeric record fields and concrete helper signatures (`hls_nums`, `hls_fixed`, and `hls_serial`), explicit numeric conversions, arithmetic, and bindings/branches carrying those values. Opaque provider results and structural equality retain XLS's ordinary type checking. Known integer/noninteger pairs are rejected, including `u1` versus Boolean values: sharing a bit representation does not make `1 =:= true` valid. This does not implement Erlang's total order between unrelated term kinds. Use a concretely typed helper or explicit `hls_type:as/2` when an otherwise opaque integer result needs mixed-width comparison.

Widening applies only to the comparison inputs. It cannot recover overflow in the arithmetic that produced them; wrap those intermediates explicitly when BEAM must observe the same fixed-width result. These are ordinary integer comparisons, not the half-range temporal order provided by [serial counters](serial-counters.md).

### Integer division and remainder

Translated `div` truncates toward zero, and `rem` has the dividend's sign (or is zero). Operands must have the same XLS integer width and signedness; literals can take that type from context. A zero divisor produces a source-located `badarith` failure. The existing failure carrier suppresses the failed callback's result, retains the first selected failure, and rejects failed constant initializers. Unselected branches do not fail. In guards, the error rejects the current guard sequence and allows later semicolon alternatives or clauses; see [control flow](control-flow.md).

For nonzero divisors and representable quotients, these operations agree with Erlang on the same input integers. The signed minimum divided by `-1` is the one quotient overflow: XLS wraps to the signed minimum, while BEAM returns the positive bignum/integer. This is fixed-width overflow, not `badarith`. Use `hls_nums:wrap(Type, X div Y)` when the modular result is intended on both targets, or widen **both operands before division** when the mathematical quotient is needed. For example, `-128 div -1` becomes `-128` at `s8` width and `128` at `s16` width; its remainder is zero at both widths. Wrapping after a quotient cannot recover the wider mathematical result.

Signed `rem` uses the static [`hls_integer.x`](../apps/hls_compile/priv/xls/lib/hls_integer.x) helper. It changes a signed divisor of `-1` to `+1`, preserving the zero remainder while preventing the signed-minimum remainder from reaching LLVM's overflowing `srem` operation in XLS's x86 JIT. Unsigned divisors are unchanged. This adds a signed-divisor test and selection; it does not change the arithmetic contract. [`xls_srem_overflow_repro.x`](../apps/erl_hls/test_data/xls_srem_overflow_repro.x) retains the raw upstream case for checking a future XLS release.

The same intermediate-width rules apply inside guards. A comparison after an overflowing quotient can select a different clause on BEAM and XLS; matching boundary codecs alone does not prevent that. Neither this failure check nor a type annotation turns BEAM's ordinary arithmetic into a fixed-width evaluator.

Variable division and remainder can synthesize substantial combinational logic. A dynamic divisor adds a zero test to the existing failure carrier; a literal nonzero divisor needs no such test. There is no new history buffer or division-specific actor-state field; XLS may pipeline the checking logic. A guard's divider still exists in hardware even if selection prevents its result from being observed. Choose constant divisors, narrower operands, or application-specific algorithms when area or timing matters; no general area or timing bound is implied here.

### Integer shifts

`bsl` and `bsr` accept independently typed integer values and counts. A negative count reverses direction: `X bsl -N` shifts right, and `X bsr -N` shifts left. Right shifts sign-extend a signed value and zero-extend an unsigned value. Counts retain their full width, including the most negative signed count; they are never reduced modulo the value width or truncated to 32 bits.

The result keeps the shifted value's width and signedness. A left shift discards bits beyond that width. At or beyond the value width, a left shift returns zero; a right shift returns zero for a nonnegative value and `-1` for a negative signed value. To make BEAM observe the same modular result before a comparison, division, or subsequent right shift, wrap the intermediate explicitly:

```erlang
Value = hls_type:as(hls_nums:s8(), -64),
Count = hls_type:as(hls_nums:s16(), 2),
Shifted = hls_nums:wrap(hls_nums:s8(), Value bsl Count),
true = Shifted =:= 0.
```

The value must have its intended type **before** shifting. In particular, use `hls_type:as(hls_nums:u32(), 1) bsl Count` for a 32-bit bit mask. Casting the result afterwards cannot recover bits lost from a narrower operand. A direct untyped literal shifted by a runtime count is rejected with `untyped_shift_value`; give named literals explicit types too. When both operands are untyped integer constants, including simple aliases and nested arithmetic, the compiler evaluates the expression as an Erlang constant, allowing `hls_nums:wrap(hls_nums:u8(), 1 bsl 8)` to normalize to zero. Signed integer literals are accepted in guards as well as bodies.

Shifts on typed values use the static `hls_integer::shift` helper, including literal overshifts that DSLX's primitive constexpr-shift validation rejects. An unsigned count needs only the requested direction after specialization; a signed dynamic count can require both shift directions, magnitude logic, and selection. Constant shifts simplify to wiring and sign/zero fill after inlining. There is no new actor state or failure field. Huge effective left shifts on BEAM can exhaust its bignum resources (`system_limit`); fixed-width hardware produces the modular result without allocating that intermediate. VM resource exhaustion is outside the arithmetic agreement contract.

## Explicit floating-point operations

`hls_float` provides `add/3`, `sub/3`, `mul/3`, `eq/3`, and `lt/3`. Their first argument selects `hls_nums:float16()`, `float32()`, or `float64()`. The remaining arguments and the result are ordinary BEAM floats (Booleans for comparisons). Each call is a precision boundary:

```erlang
Sum = hls_float:add(hls_nums:float32(), X,
    hls_float:literal(hls_nums:float32(), 1.0)),
Delta = hls_float:sub(hls_nums:float32(), Sum, X).
```

For `X = 16777216.0`, `Delta` is positive zero on both targets. Multiplication followed by addition is two separately rounded operations; it is never implicitly fused.

The CPU implementation first normalizes operands to the declared format using its codec, then flushes subnormal operands to zero with their sign preserved. It computes addition, subtraction, and multiplication using exact integer significands and binary exponents, rounds once to nearest with ties to even, and flushes subnormal results to signed zero. Rounding can promote a value immediately below the minimum normal to that normal. The exact intermediate avoids binary64 double rounding and retains all 106 significand bits of a binary64 product before rounding.

The XLS implementation calls the corresponding `apfloat` operations with explicit exponent and fraction widths. Float fields and helper signatures use qualified `apfloat::APFloat` structs. Record and nested list/vector codecs flatten and reconstruct these structs without changing their bit patterns, including signed zeros and subnormals. Ordinary integer-only providers retain their direct bit casts and do not import the floating-point library.

`hls_float:literal(T, Number)` supplies a typed compile-time constant in translated code and codec normalization on BEAM. It preserves finite subnormals; flushing happens when an arithmetic operation consumes the value. Its value argument must be a literal in translated code. Runtime format conversion is not implemented: an XLS variable passed to an operation must already have that operation's precision. XLS rejects a mismatched float format or an integer passed in its place. Bare float literals must be given a type with `literal/2`; ordinary `+`, `-`, and `*` do not implement floating-point arithmetic on XLS structs.

`eq/3` and `lt/3` compare the normalized, flushed values numerically. In particular, positive and negative zero compare equal, and neither is less than the other. This differs from Erlang's strict `=:=`, which distinguishes their signs in OTP 27 and later. Use these explicit comparisons when controlling an actor from a numerical result.

Overflow raises `badarith` on BEAM. In hardware, a nonfinite operand or result produces a source-located `badarith` failure code. The compiler propagates that failure through helpers and selected branches with the same first-failure rule as other expressions; an unselected operation cannot fail the callback. Failure payloads are placeholders. The [terminal actor failure policy](control-flow.md#guards-and-failures) applies: GS services preserve committed state and latch the first failure until coordinated reset; their proxies retire the endpoint rather than returning a normal application reply. State-machine entries suppress the entire failed effect batch. A wire pass-through or storage operation does not validate arbitrary nonfinite bit patterns; those remain outside the host codec contract.

There is no floating-point division, fused multiply-add, implicit mixed-format conversion, or general float operator inference. These need separate arithmetic policies and agreement tests. The explicit operations provide exact agreement at the declared rounding points; they do not establish an error bound for an approximate algorithm.

## Extending arithmetic support

Explicit operations keep ordinary ERTS values while declaring the places where precision changes. The compiler can later infer necessary conversions and eliminate redundant ones. Modular polynomial regions can often defer normalization; division and comparisons need attention to the particular widths. Fixed-point multiplication must account for the combined fractional scale, and `hls_vec:dot/3` requires a sufficiently wide accumulator before any subsequent wrapping or saturation.

An exact execution reference should evaluate typed operations with their declared intermediate widths and float policies, using the XLS interpreter/JIT where practical. Ordinary ERTS execution remains useful for algorithm development. Approximate numerical kernels can instead declare error tolerances over specified inputs and an explicit rounding schedule. Actor control, routing, and protocol observations still require exact agreement. A tolerance on one arithmetic operation is not automatically a bound on a complete computation.

## Executable coverage

- `hls_float_tests` checks every binary16 encoding against an independent arithmetic decoding reference: all 63,488 finite encodings repack exactly, and all 2,048 nonfinite encodings are rejected. It also checks every midpoint between adjacent finite binary16 magnitudes, both signs, and the immediately neighboring binary64 values. Binary32/binary64 tests cover every exponent, both signs, fraction boundaries, and deterministic additional bit patterns.
- Float tests cover rounding ties and adjacent values, both overflow signs, finite rounding at the overflow threshold, subnormals, signed underflow, numeric coercion, recursive normalization, and exact-packing rejection.
- Integer/fixed-point tests cover checked boundaries, intentional wrapping of large bignums, idempotence, wire agreement, scale preservation, and the distinction between saturation and wrapping.
- `bash tools/test_integer_arithmetic.sh XLS_ROOT` compares explicitly wrapped BEAM division/remainder with DSLX/JIT and optimized RTL at signed and unsigned 8/16/32/64-bit widths. RTL exhausts all 8-bit pairs and samples boundaries and a deterministic spread at larger widths. The same scalar regression also checks static expressions, aliases, and guard/body failures against BEAM. The control-failure regression checks guard alternatives, short-circuiting, first failures, zero-divisor initializers, and stalled service replies.
- `bash tools/test_comparisons.sh XLS_ROOT` checks all six comparison operators and four signedness pairings across widths 1–128, including exhaustive byte pairs, independent literal bounds, and a framed actor under output stalls. Expected results come from BEAM.
- `bash tools/test_integer_shifts.sh XLS_ROOT` compares lowered shifts across 12 value/count type combinations, including 128-bit values and 64-bit counts. RTL exhausts all four signedness combinations of 8-bit values/counts. Wider tests cover direction reversal, signed-count minima, overshifts, and counts above 32 bits. The reference executes BEAM shifts directly for counts up to magnitude 1,024; larger counts use the equivalent width-saturated count to avoid enormous bignum allocations. The control-flow service tests additionally exercise literal counts, wrapping before comparisons, guard fallthrough, and stalled replies at three pipeline schedules.
- `hls_numeric_dslx` lowers actual Erlang wrapping expressions and compares their XLS results with BEAM values. `hls_numeric_semantics.inc.x` records the integer-division and float-cancellation counterexamples and verifies XLS's subnormal behavior. The simulation preparation and CI runner include these tests.
- `tools/test_float_arithmetic.sh` lowers real Erlang operations for binary16/32/64, compares selected cases with the DSLX interpreter and JIT, and replays boundary and deterministic bit-pattern corpora through optimized generated RTL. Macro-configured actors exercise public message packing, nested vector codecs, initialization, overflow errors, unselected overflow, recovery, and stalled replies.

## Retained host record codecs

`hls_record_codec:bind(Name, Fields)` retains a checked ordered record schema independently of an actor module's generated `pack` and `unpack` functions. `width/1` returns its captured width; `pack(Codec, Value)` and `unpack(Codec, Bits)` use the existing `hls_record`/`hls_type` machinery, including nested records, field padding and provider normalization. Decoding returns `{Record, Rest}`. Framing, selectors and canonical repacking remain caller responsibilities. The codec is a trusted, serializable local runtime value, not a network format or validation boundary for supplied terms. Creating and using it requires `hls_core`, not compiler modules.

The retained schema uses the currently loaded implementations of its type providers. Each constructor name and argument list denotes a stable encoding contract: accepted values, normalization, bit order, signedness and padding must retain their meaning across compatible updates. Incompatible encodings use a distinct constructor name or explicit version argument, allowing a provider to support old and new descriptors together. Provider and helper implementations may change without changing deployment bindings when this contract is preserved.

`check/1`, packing and unpacking verify current descriptor-provider availability, required callbacks and total packed width. They do not establish semantic compatibility: same-width encoding changes, compensating field-width changes and an incompatible helper update can pass. Canonical repacking does not prove agreement with an older hardware implementation. Helpers are resolved through normal module dispatch and may fail when first used. Providers and Erlang/OTP remain trusted implementations; no implementation identities or reload locks are retained.

The application coordinates software upgrades and any session retirement, queued-message conversion or hardware replacement required by a changed encoding. A retained descriptor keeps selecting its original schema through actor-module reloads; it does not migrate actor state or messages. Callers finish encoding and validation before queue admission or external I/O.
