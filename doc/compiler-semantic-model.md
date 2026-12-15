<!--
Project: FreeBASIC compiler
File: compiler-semantic-model.md
Purpose: Define the semantic sidecar contract for compiler tooling.
Responsibilities: Describe records, identities, provenance, limits, and validation.
This file intentionally does NOT contain independent parsing or linter rules.
-->

# FreeBASIC compiler semantic model

`-semantic-model <file>` writes an opt-in, self-describing binary sidecar from
compiler-selected symbols, typed expressions, and procedure ASTs. It enables
source observation without enabling language debug options or changing
predefined configuration values such as `__FB_ERR__`. Consumers can compile to
a temporary object, or use normal emission-only compilation with `-r`.

`-semantic-type-abi native|stable-v1` selects the numeric datatype encoding in
the sidecar, including builtin-mangling subtype bits. Ordinary compiler builds
default to `native`, whose `Y` table describes the compiler's current enum.
The dedicated semantic build can select stable IDs by default with
`BUILD_FBCFLAGS=-d FBC_SEMANTIC_STABLE_TYPE_ABI`. An explicit command-line
selection overrides either default. The ABI setting belongs to the serial
compiler invocation and persists across its input modules.

Stable-v1 retains the original schema-27 primitive slots 0 through 26 and puts
`integer128` and `uinteger128` at 27 and 28. This prevents inserting an internal
compiler type from shifting existing client identities. For example, stable
Single, Double and String remain 15, 16 and 17; the current native enum places
the two wide integers at 15/16 and those three types at 17/18/19. Conversion
changes only the independent five-bit base and builtin-mangling fields, leaving
pointer depth, const qualifiers, ByRef flags and sentinel bits intact.

`CAP ... stable-primitive-type-abi-v1 available` identifies stable-v1 output.
`CAP ... extended-integer-type-abi available` identifies the complete 29-slot
table. Consumers must validate the complete table and its names, rather than
accepting a contiguous prefix or assuming that an unavailable stable capability
means the native table has only 27 slots. Existing signed/unsigned `C` value
kinds carry at most 64 integer bits. Wider constants are not published through
those carriers; a missing value does not establish a narrowed constant.

The supplied Python `Model` validates either vocabulary and checks it against
the encoding capability when present. `model.datatype_abis` identifies the
encoding per module. Raw rows, type codes and primitive identities retain the
chosen encoding; validators resolve primitive families through that module's
`Y` dictionary. Normalized type meaning remains the same across encodings.
Reduced modes identify the encoding from their explicit capabilities while
retaining their deliberate omission of target layout tables. Older reduced
models without those receipts report the encoding unavailable.

`-semantic-extra-facts <list>` requests additional full-model source
observations. The comma-separated names are `hints`, `declarators`, `keywords`,
`macro-access`, `includes`, `builtins`, `literal-groups`, `preprocessor`,
`initializers`, `type-shapes`, `native-bytes` and `numeric-conversions`.
The `all` option requests all twelve. Repeated options accumulate requests.
The complete request `none` clears them. Names are case-insensitive, surrounding
spaces are ignored, and unknown names or empty list fields are rejected before
the request is changed. No extra group is enabled by default.

In a full model, `numeric-conversions` enables the `source-numeric-conversions`
and `source-numeric-truth-inputs` capabilities. When supplying an external
bundle, the caller must request the groups its consumer needs at export time.
A reader cannot add missing observations to a completed bundle.

The groups publish identifier type-hint inputs and completion counts; native
declarator membership and formal-list closure; parser-consumed keyword origins;
and macro source read/write/address roles. Their named capabilities are
`identifier-type-hints`, `native-declarator-lists`, `source-formal-list-closure`,
`consumed-lexical-keywords` and `macro-source-access-roles`. A capability remains
unavailable when its group was not requested or the selected model mode omits
the required facts. Macro-access observations additionally need macro
provenance. Request configuration persists across modules while each module's
observations and completion counts reset. These are compiler facts, not rule
selection or permission to reconstruct missing syntax from text.

The same `macro-access` request publishes `macro-source-access-node-bindings`.
A surviving tagged node has `K node <node-id> macro-source-access-reference
<reference-id>`. Its reference selects the exact variable/member `MR` occurrence
and the matching `macro-source-access:<reference-id>` role. These are not B
ordinals. A transparent ByRef/array wrapper may retain the tag; clients must
follow its native value edge rather than substitute a source-location match.
Each available module has one global-namespace-owned
`macro-source-access-node-count:<module-id>` closure, including zero. It counts
surviving associations, which can include AST copies of one occurrence. Source
occurrence counts remain independent: lowering can replace or remove a tagged
node. Generated cleanup has no original access tag and acquires no association.
Reduced models, compact macro provenance and unrequested captures omit these
observations and mark their capability unavailable. The facts do not establish
callee purity, hidden aliases or the lifetime of a proposed reference.

The `includes` group publishes `counted-include-requests` and
`include-request-scopes`. Per-source request closure includes repeated once-only
requests, distinguishes written directives from compiler preincludes, and links
each request to its native procedure, block, namespace and compound owners.
These observations describe accepted preprocessing and scope, including quiet
requests; inactive source text does not establish a request.

The `builtins` group publishes `counted-builtin-function-uses`. It links accepted
grammar intrinsics and original runtime-library calls to their physical or macro
binding owners. Lowered helper calls do not become additional source calls. This
group needs full-model macro provenance, as does `preprocessor`.

The `literal-groups` group publishes `string-literal-adjacency-inputs`. Original
implicit string joins retain the two child expression identities before folding
releases their AST nodes. Module completion counts close the observation stream;
explicit concatenation and final folded values remain separate facts.

The `preprocessor` group publishes `counted-preprocessor-events`. Its module
closure `preprocessor-event-counts:<module>` stores five tab-separated counts,
in order: `PPB`, `PPD`, `PPE`, `PPT`, `ML`. Counters advance only after successful
record publication and reset at each module boundary. This permits a consumer to
check complete guard evidence without reconstructing directives from source.

The `initializers` group publishes `array-initializer-input-closure`. Existing
original array-element facts remain available independently. When requested in
a full model, each accepted element also has an `array-initializer-target` edge
from its original expression to its array symbol; the edge rank is the one-based
innermost dimension. One `original-array-initializer-count` property on the
module's global namespace symbol closes the stream, including zero elements.
The counter resets between modules. Scalar initializers, defaults and implicit
runtime helper arguments do not acquire array-element roles.

The reference reader converts Windows filename bytes only at its filesystem
boundary: strict UTF-8 takes precedence, followed by the host ANSI code page for
legacy bytes. Serialized identities remain unchanged. Current size and digest
checks still reopen the actual file on every operation; a same-size edit is stale.
The normal semantic-sidecar runner covers both compiler-observed path spellings.

Identifier-hint inputs retain an independent source binding or macro owner.
Compiler-generated unnamed parameters can exist for ABI checking without any
physical identifier token. They do not publish hint inputs when they have neither
a source range nor a macro origin. This preserves the completion count without
adding artificial runtime reads or changing existing binding records. The normal
semantic-sidecar runner checks this boundary with function-pointer formals.

`-semantic-bundle <prefix>` publishes the complete model as
`<prefix>.fbcsem` and the matching structured diagnostics as
`<prefix>.fbcdia` from one compiler invocation. The two files retain their
independent versioned formats and transactional completion markers. A consumer
must validate both files and the model's `FILE` hashes before reusing the pair;
the shared prefix is naming infrastructure, not a promise that stale sources
remain valid.

`-semantic-model-expressions <file>` retains `M`, `E`, and dependency records,
with the same versioned header and completeness footer. It omits symbols,
bindings, signatures, values, implicit relationships, and serialized ASTs.
Its expression symbol/subtype IDs are zero. Provenance records contribute to
the detail count in every mode. The full and
expression-only modes retain completed binary precedence results, unary
results, and member/index/call prefixes. These are completed parser results,
not a reconstructed source tree.

`-semantic-model-bindings <file>` retains compiler symbol identities, resolved
token bindings, selected implicit calls, dependency records, and source
provenance. It omits typed-expression records and the procedure AST dump, so
edit validation can keep complete identities without retaining unrelated AST
details. It is not an expression-typing substitute.

`-semantic-model-compact` can accompany any semantic-model mode to omit the
verbose macro-expansion graph (`MD` through `MR`). It does not change macro
evaluation or the selected symbols, bindings, calls, expressions, dependencies,
conditional facts, or ordinary source provenance. Use it when a consumer needs
those compiler facts but does not need per-expansion argument and replacement
segments. The default retains the complete macro graph.
Full compact models keep a bounded in-memory map of macro invocation locations
so generated typed expressions can still point to their call sites. The map is
not serialized and does not make macro-expansion or macro-reference capabilities
available.

The exporter observes the compiler; it does not resolve names independently.
Each artifact describes one compilation context. Tooling can retain that
context incrementally when the compiler, arguments, source hashes and include
resolution still match. It remains responsible for project state and process
lifetime.

### Direct array variable mutations

Full models with macro provenance publish
`native-array-variable-mutation-inputs`. The focused
`tooling/semantic-array-mutations.bas` observer records direct variable targets of
source ERASE, REDIM and REDIM PRESERVE before runtime lowering consumes their AST.
DIM allocation is not a source REDIM operation. Field and indirect places keep
their ordinary source uses but are outside this direct-variable family.

Each `K symbol <array-id> native-array-mutation:<ordinal>` payload contains the
operation kind, statement ID, source-context ID, `variable` or `expanded` place,
and macro identity. Its matching H self-relation identifies the selected array;
LOC/MR records preserve the original operand location or macro origin. Ordinals
start at one per module. A global-namespace-owned
`native-array-mutation-count:<module-id>` closes the sequence, including zero.
The compiler resets the count for each source module in a multi-root invocation.

Reduced or compact macro models mark the feature unavailable and omit its
observations. This is a small ordinary full-model input, independent of the
optional token observation groups. It does not establish alias effects, prove
that an array is useful or change allocation, construction or cleanup behavior.

## Completion and transactions

A full model is complete only after a successful invocation writes a valid
`END`. Module records are staged and committed after successful parsing.
Parser restarts and failed modules discard their attempted records. A failed,
interrupted, oversized, or otherwise incomplete model must be rejected.
Successfully committed earlier modules can remain in an incomplete file.
The `-pp` option writes preprocessed text while retaining compiler language
validation, so its model follows the same completion rules.

Compact output supports an explicitly incomplete recovery form. A module that
recovered from compiler-reported source errors has an `R` record and the file
ends with `RECOVERY`, not `END`. This does not make its facts authoritative.
Consumers must reconcile physical ranges with their primary parser's invalid
or recovered regions, withhold overlapping facts, and mark retained facts
provisional. A full-model reader must reject recovery output. Interrupted
processes do not write a recovery footer.

## Binary transport version 1

The default transport begins with `FBCSEMB1` and an LF. A bounded ASCII header
describes the schema, compiler producer, export mode, available capabilities,
integer encoding and dictionary. Each `record` definition assigns a byte ID to
a semantic record name and describes its ordered fields and arity. `DATA` and
an LF terminate the header. The remainder is binary, including the ordinary
`END` or `RECOVERY` completion record.

`inc/fbc-semantic-elements.bi` is generated from the record table below.
`inc/fbc-semantic-binary.bi` owns the portable codec. Fblint vendors identical
copies. Check both copies and the documented definitions with:

```text
python build_scripts/update-semantic-binary-contract.py --linter-root C:/fblint
```

Use `--write` when intentionally updating the contract. The integration gate
rejects a producer/consumer copy mismatch. Transport version and semantic
schema are separate: this changes how schema-27 facts are represented, while
preserving their identities, ranges, values, capabilities and completion rules.

Each frame is a four-byte little-endian payload length, followed by a one-byte
record ID, a one-byte count of fields after the tag, and encoded values. The
logical `FBCSEM` record is supplied by the header's schema and producer fields.
No host pointer, native integer layout or structure padding appears on disk.
Values use canonical unsigned LEB128 tokens. Their low three bits identify the
encoding; the remaining bits hold the value, length or dictionary ID:

| Low bits | Meaning |
| --- | --- |
| 0 | Empty field; the remaining bits must be zero |
| 1 | Unsigned decimal integer |
| 2 | Negative decimal integer, stored as its nonzero magnitude |
| 3 | Previously defined string ID |
| 4 | Byte length followed by a new string; assigns the next dictionary ID |
| 5 | Byte length followed by literal bytes without interning |
| 6 | String token for a prefix ending in `:`, followed by a numeric suffix varint |
| 7 | Count followed by 2 through 256 encoded components, joined as escaped tabs |

Canonical integers of at most 61 bits use numeric tokens; other spellings
remain exact strings. Strings retain the schema's byte-safe escapes. Prefix
tokens keep observation keys such as `type-declaration-spelling:1234` from
creating a unique dictionary entry for every identity. Dictionary IDs begin
at one and follow encounter order. Forward references, malformed varints,
truncated frames and bytes following the completion record are invalid.
Structured values preserve nested observation receipts without repeating long
textual tuples for each source identity. They cannot nest and require the
`structured-values` version-one capability.

The writer stages compact bytes directly. Its dictionary rolls back with
discarded modules and replaced adjacent expression facts. It interns at most
262,144 strings and 64 MiB of string bytes, then uses literal tokens. Native
readers retain the compact record pool and dictionary and index field offsets;
they do not expand an entire model into a second TSV allocation. The native
wire limit remains 1.75 GiB, with a 64 KiB header and 64 MiB per-frame ceiling.

Header `cap` entries name a capability, version and required flag. Unsupported
required capabilities fail explicitly; unknown optional ones can be ignored.
All six metadata fields are required and nonempty. The export mode is `full`,
`bindings` or `expressions`; a reduced mode cannot satisfy a full-model request.
Header bytes are ASCII, and capability versions are positive canonical decimals.
Full fblint analysis requires `core`, `source-revisions`, `native-types` and
`control-flow`, all at version one. Module `CAP` records continue to describe
the individual semantic observations available to rules. Recovery and reduced
models cannot satisfy the complete-model gate.

`-semantic-model-text` selects the diagnostic TSV transport. It can accompany
any export mode and preserves the same logical records. It is useful for
inspection, mutation fixtures and exact binary/text comparisons.

## Incremental fblint use

Fblint keeps compiler artifacts under the semantic compiler's adjacent
`.semantic-cache/fblint-v2` directory. `--semantic-cache <directory>` selects
another parent directory when needed. An ownership marker and process lock
protect the cache; publication commits its manifest after checked artifact
writes. Cache failures fall back to ordinary compilation.
Compiler workers own private C stdio streams for cache I/O and streaming SHA-256,
so they do not compete with the main thread for FreeBASIC file-number slots.
Cache publication takes a nonblocking CRT/POSIX byte-range lock. A process-local
gate prevents competing threads from closing a POSIX process-scoped lock; the
host releases the lease if its owner exits. Unavailable locks cause cache misses.
Eviction removes each enumeration anchor last, preserving bounded cleanup after
an interrupted deletion.

The storage and semantic-launch paths support native Windows, Linux, Haiku and
DOS builds. POSIX arguments use shell quoting; DOS uses FBC response files rather
than a long command tail. Private output directories are reserved with atomic
`MKDIR` and retained through cleanup. Native POSIX and DOS requests retain the
compiler's architecture unless `--compiler-target` overrides it. DOS uses 8.3 temporary and
cache names under `semcache/fblint2`; manifests retain the complete request hash,
so a shortened filename collision cannot authorize a different cached request.

Compiler artifacts are keyed by compiler SHA-256, the complete normalized
request, working directory and environment. Reuse verifies every compiler
`FILE` SHA-256 and rechecks `INC` search outcomes. A changed root rebuilds that
root; a changed include rebuilds its dependent roots. Preserved timestamps do
not hide changes, and a newly introduced include that shadows an earlier
resolution invalidates reuse. Header facts belong to the compilation context
that produced them, since defines, target and earlier declarations can change
their meaning.

Accepted independent roots also retain final lint findings. Their keys include
the linter's own SHA-256, configuration, all command arguments, the complete
project-index metadata used by cross-file rules and the preceding publication
state. Unchanged roots replay their findings after source and include checks.
Source hashing and include-search probes are deduplicated across roots: each
distinct reused revision is hashed once on first use and once at completion.
Their bounded audit tables retain unique inputs rather than copying the SDK
dependency manifest for every root. `semantic_cache_source_hashes` counts this
source-audit work separately from compiler and artifact hashes.

A final audit verifies reused inputs again. Shared-root/bundle analysis keeps
its validated in-process replay path. Source repair, linking, stdin, failed
analysis and incomplete fact retention do not reuse persisted lint findings.

Models that expand date, time or command-line predefined macros report the
`cache-stable-inputs` capability as unavailable and bypass persistent reuse.
Generated module basenames remain stable inside private temporary directories,
so compiler-generated aliases do not acquire an identity from a random filename.

Compiler artifacts retain at most 512 MiB in total and 256 MiB per entry.
Finding entries retain at most 64 MiB in total, with 4 MiB limits on each data
file and dependency manifest. Both caches cap entry counts and evict only their
owned files. Interrupted or corrupt entries are cache misses. `--no-semantic-cache`
disables both persistent caches; `--no-semantic-result-cache` retains compiler
artifact reuse while rerunning analysis. `--timings` reports cache hits, stores
and actual compiler launches separately.

Run the producer/consumer gate with:

```text
python tests/semantic-sidecar/test_binary_transport.py --fbc bin/fbc.exe --linter C:/fblint/fb_linter.exe --receipt build/semantic-binary-results.json
```

It checks all export modes, identical logical facts, native malformed-input
rejection, content-hash invalidation, include shadowing, cache corruption,
project-index changes and ordered finding replay.

## Schema version 27

The table describes the logical fields. In diagnostic text output, fields are
separated by tabs and the wire representation is ASCII. A percent sign,
every byte below 32, and every byte at or above 127 is encoded as `%HH`, using
two uppercase hexadecimal digits. Printable ASCII otherwise remains literal.
This preserves compiler strings, accepted legacy source bytes, and filesystem
names without assuming they are all UTF-8. Decode percent escapes exactly once
to bytes, then decode valid UTF-8 or retain the original bytes. The Python
reader uses `surrogateescape` for reversible non-UTF-8 bytes. `%25E9` represents
the literal text `%E9`, not byte E9. Counts below include the record tag.

| Record | Fields after the tag | Count |
| --- | --- | --- |
| `FBCSEM` | schema version, compiler version | 3 |
| `NT` | subject domain, subject ID, role, primitive name, nominal symbol ID or zero, pointer depth, reference flag, const qualifier bits, storage bytes or empty, mangling modifier or empty | 11 |
| `PH` | phase ID, procedure symbol ID, phase name, emitted flag | 5 |
| `NP` | AST node ID, phase ID | 3 |
| `EV` | parent AST node ID, evaluated AST node ID, ordinal, condition | 5 |
| `CB` | control-flow block ID, phase ID, ordinal | 4 |
| `CN` | block ID, root AST node ID, ordinal | 4 |
| `CE` | phase ID, source block ID, target block ID or zero, transfer kind, label symbol ID or zero | 6 |
| `CL` | phase ID, label symbol ID, defining block ID | 4 |
| `DI` | diagnostic ID, severity, compiler code, message, detail, custom text, path, line, source context ID or zero, statement ID or zero, procedure symbol ID or zero | 12 |
| `M` | source path | 2 |
| `D` | source path | 2 |
| `S` | ID, name, symbol class, data type, subtype ID, scope, attributes, procedure attributes, length, offset, lexical parent ID | 12 |
| `B` | symbol ID, role, physical flag, source path, start line, start column, end line, end column | 9 |
| `I` | owner symbol ID, selected procedure ID, owner UDT ID, relationship kind, physical flag, source path, start line, start column, end line, end column, target signature | 12 |
| `P` | procedure ID, name, symbol class, data type, subtype ID, start line, end line, source path | 9 |
| `V` | symbol ID, procedure name, variable name, type kind | 5 |
| `N` | ID, parent ID, child edge, AST class, raw operator, operator code, operator kind, data type, symbol ID, subtype ID, source line, source path | 13 |
| `E` | ID, physical flag, source path, start line, start column, end line, end column, AST class, raw operator, operator code, operator kind, data type, symbol ID, subtype ID, source type spelling | 16 |
| `R` | schema version, expression count for the preceding module | 3 |
| `END` | schema version, module count, procedure count, symbol count, type-fact count, node count, expression count, binding count, implicit-call count, dependency count, dependency-complete flag, detail count | 13 |
| `RECOVERY` | schema version, module count, expression count, recovered-module count, binding count, dependency count, dependency-complete flag | 8 |
| `T` | symbol ID, current name, class name, type kind, type spelling, data type, subtype ID, lexical owner ID, namespace ID, attributes, procedure attributes, status, length, offset, alias, visibility, storage, origin | 19 |
| `A` | symbol ID, rank, dimension, bound kind, lower bound, upper bound | 7 |
| `F` | procedure ID, kind, calling convention, explicit parameter count, optional parameter count, returns-by-reference flag, ABI result data type, ABI result subtype ID, return method, operator code, overridden procedure ID, vtable index | 13 |
| `G` | procedure ID, parameter ID, source ordinal, passing mode, optional flag, array rank, body variable ID, instance flag | 9 |
| `U` | symbol ID, kind, base type ID, alignment, unpadded length, options, ABI result type, abstract method count, enum element count, scope start line, scope end line | 12 |
| `C` | identity domain, ID, value kind, encoded value | 5 |
| `H` | source domain, source ID, target domain, target ID, relationship kind, ordinal | 7 |
| `K` | identity domain, ID, property name, property value | 5 |
| `J` | AST node ID, ordinal, normalized unsigned case value, label ID | 5 |
| `O` | operator code, operator kind, selected procedure ID, physical flag, source path, start line, start column, end line, end column | 10 |
| `Q` | module source path, target ID, CPU ID, language, backend, pointer bytes, byte order, wchar bytes, default integer data type | 10 |
| `Y` | data type, name, class, storage bytes, natural alignment, signed flag | 7 |
| `ASM` | node ID, token ordinal, text/symbol kind, symbol ID or zero, byte-safe token text | 6 |
| `DCL` | occurrence ID, symbol ID, declaration role, written name, physical flag, source path, start/end range, module ordinal, statement ordinal | 13 |
| `CTX` | configuration identity, module ordinal | 3 |
| `OPT` | configuration identity, option domain, option name, integer value | 5 |
| `USE` | subject domain, subject identity, configuration identity | 4 |
| `FILE` | revision ID, opened source path, byte count, SHA-256, encoding, regular/stream kind | 7 |
| `SRC` | context ID, parent context ID, revision ID, module ordinal, context kind, include depth, requested path, physical flag, directive path, start/end range | 14 |
| `SRE` | context ID, revision verification result | 3 |
| `INC` | occurrence ID, parent context ID, requested path, resolved path, outcome, physical flag, directive path, start/end range | 12 |
| `MAP` | context ID, logical line, logical path, physical flag, directive path, start/end range, remap occurrence ID | 11 |
| `ORIG` | subject domain, subject identity, source context ID | 4 |
| `PPB` | branch ID, parent branch ID, group ID, source context ID, configuration ID or zero, branch ordinal, directive kind, physical flag, directive path, start/end range | 14 |
| `PPD` | branch ID, evaluation state, condition truth or empty, selected flag, physical flag, final token path, start/end range | 11 |
| `PPE` | group ID, source context ID, physical flag, closing directive path, start/end range | 9 |
| `PPT` | probe ID, branch ID or zero, source context ID, selected symbol ID or zero, first identifier spelling, found flag, physical flag, query path, start/end range | 13 |
| `PPS` | inactive region ID, branch ID, source context ID, physical flag, source path, start/end range | 10 |
| `MD` | definition ID, symbol ID or zero, module ordinal, configuration ID or zero, name, kind, formal count, flags, argless flag | 10 |
| `MT` | definition ID, ordinal, token kind, value, paste-before flag | 6 |
| `MI` | attempt ID, parent attempt ID, definition ID, source context ID, configuration ID or zero, conditional branch ID or zero, phase, parent relation, physical flag, name path, start/end range | 15 |
| `MA` | attempt ID, formal ordinal, unit kind, argument text, has-source flag, physical flag, argument path, start/end range | 12 |
| `MS` | attempt ID, piece ordinal, definition token ordinal or -1, formal ordinal or -1, piece kind, output offset, output length | 8 |
| `MC` | attempt ID, unit kind, callback error code, actual callback return text | 5 |
| `ME` | attempt ID, outcome, unit kind, output length, actual replacement text, actual argument count, physical flag, final input path, start/end range | 13 |
| `ML` | occurrence ID, definition ID or zero, action, source context ID, configuration ID or zero, spelling, physical flag, declaration/undef path, start/end range | 13 |
| `MR` | subject domain, subject ID, expansion attempt ID, observed role | 5 |
| `LOC` | subject domain, subject ID, role, source context ID, physical start/end UTF-16 coordinates, start/end byte offsets, mapping state | 12 |
| `ST` | statement ID, parent statement, compound ID, procedure owner, source context, configuration, module, source ordinal, token ID/class, physical flag, opening location | 17 |
| `STE` | statement ID, parser route, outcome, physical flag, closing location | 10 |
| `BLK` | compound ID, parent compound, opening statement, procedure owner, kind, source/configuration context, physical flag, opening location | 14 |
| `BEND` | compound ID, closing statement ID, physical flag, closing location | 9 |
| `OWN` | subject domain, subject identity, statement owner | 4 |
| `CAP` | module ordinal, semantic capability, available/partial/unavailable coverage | 4 |
| `ACC` | binding occurrence ordinal, compiler-observed source use role | 3 |
| `SOP` | statement identity, accepted builtin statement operation | 3 |
| `COM` | comment identity, configuration identity, accepted marker kind | 4 |
| `EX` | result expression ID, operator family, operator code, left expression ID or zero, right expression ID or zero, source context ID, physical flag, source path, start line, start column, end line, end column | 13 |
| `Z` | define symbol ID, ordinal, token kind, token value | 5 |

The detail count totals `T`, `A`, `F`, `G`, `U`, `C`, `H`, `K`, `J`, `O`, `Q`,
`Y`, `Z`, `ASM`, `DCL`, `CTX`, `OPT`, `USE`, `FILE`, `SRC`, `SRE`, `INC`, `MAP`,
`ORIG`, `PPB`, `PPD`, `PPE`, `PPT`, `PPS`, `MD`, `MT`, `MI`, `MA`, `MS`, `MC`,
`ME`, `ML`, `MR`, `LOC`, `ST`, `STE`, `BLK`, `BEND`, `OWN`, `CAP`, `ACC`,
`SOP`, `COM`, and `EX`, including repeated snapshots.

Array-bound query properties retain the selected array, the optional source
dimension expression, and the compiler-selected dimension expression. If the
source omits the optional dimension, `array-bound-dimension` is `0` and
`array-bound-dimension-explicit` is `0`; the compiler-selected dimension still
has a positive expression identity. An explicit source dimension has a
positive `array-bound-dimension` identity and an explicit marker of `1`.
Earlier schemas have a 12-field `END`. Expression and binding modes retain
source provenance details. Unknown
schemas, tags, field counts, references, and inconsistent totals must be
rejected; readers must not silently ignore unfamiliar records.

## Identities and symbol metadata

Symbol, node, and expression IDs are positive and unique in their respective
file-wide domains. Nullable references use zero. Symbol allocation identities
are distinct from memory addresses: recycling a compiler pool node cannot
make a later local inherit an earlier local's ID.

`S` is an initial snapshot, emitted when an identity is first needed. Types can
still require completion or forward backpatching, and prototypes can still
lack their body's parameter names. Use the latest `T`, `F`, `G`, and `U`
snapshot for an ID. Locals are captured before flushing, and nested namespace,
type, enum, and scope tables are inventoried while alive. Cached formal-to-body
IDs survive flushing without dereferencing recycled variable pointers.
Unused private procedures still have semantic facts.

The lexical owner is the symbol-table owner; the namespace is the lookup-table
owner. They differ for locals and nested scopes. Anonymous aggregate containment
has an `anonymous-parent` relationship. A `canonical-symbol` relationship
connects temporary procedure headers and formal parameters to retained
prototypes, and forward types to their replacements. Follow these relationships
before comparing declarations with body references. Retired parser placeholders
can retain only their `S` snapshot.

`T` class names distinguish variables, constants, procedures, parameters,
defines, keywords, labels, namespaces, enums, types, unions, fields, typedefs,
forward types, scopes, and namespace imports. Raw classes and flags remain
compiler-specific diagnostic detail. Type kinds are `pointer`, `numeric`,
`dynamic-string`, `fixed-string`, `aggregate`, `procedure`, and `other`.
ZSTRING/WSTRING storage is classified as fixed string even though its code
units have the compiler's integer data class. A procedure-pointer variable is
a pointer; its subtype supplies the signature.

Visibility is `public`, `protected`, or `private`. Storage is `parameter`,
`field`, `constant`, `external`, `static`, `local`, `shared`, `global`, or `none`.
Origin is `source` for an observed declaration, `runtime` for a registered
runtime symbol, or `compiler` for other compiler-created symbols. This includes
generated storage and implicit declarations. Raw flags allow finer distinctions.
Field offsets and completed type sizes describe target layout. Local stack
offsets can remain zero because backend stack allocation follows export.
Type spellings are compiler-produced display text, not a substitute for type
and subtype identities.

`V` records describe variables. Their procedure name is empty for namespace
and global storage. `P` records describe parsed procedure bodies, including
compiler-generated procedures. Their lines and filenames are informational;
they are not verified edit ranges.

## Signatures, arrays, layouts, and relationships

`F` kinds are `sub`, `function`, `constructor`, `destructor`, `property-get`,
`property-set`, `operator`, and `procedure-pointer`. Calling conventions are
`cdecl`, `stdcall`, `stdcall-ms`, `pascal`, `thiscall`, and `fastcall`. Explicit
parameter counts exclude THIS and include a variadic marker. ABI result fields
retain the compiler's lowering decision alongside the source result in `T`.

`G` modes are `byval`, `byref`, `bydesc`, and `vararg`. Written parameters have
ordinals starting at zero; THIS has ordinal -1 and instance flag 1. Zero body
variable ID means no body storage was observed. Default initializer trees use
`default-initializer` relationships. Retained field, global, and static
initializers use `initializer`. Their AST roots belong to the owning symbol,
have source line zero, and carry no editable range.

`A` dimensions start at zero. A fixed array has a `fixed` record per dimension.
An unresolved ellipsis uses `unknown` with an empty upper bound. Dynamic arrays
have one `runtime` record, dimension -1, and empty bounds; rank -1 means unknown
rank. Runtime allocation bounds are not fixed declaration bounds. A variable's
length is its element size, not total array storage. Descriptor relationships
identify its compiler-generated storage and type.

`U` describes types, unions, enums, and scopes; inapplicable fields are zero.
The base ID identifies the actual base type, not a hidden base storage field.
Enum element values are named `C` constants. Scope lines are logical parser
lines, with zero for unavailable locations, and are not editor ranges.

`H` domains are `symbol` and `node`. Relationship kinds are:

- `canonical-symbol`, `imports`, `anonymous-parent`, `overload-next`, `overrides`,
  and `label-scope`;
- `initializer`, `default-initializer`, `array-descriptor`,
  `array-descriptor-type`, and `result-variable`;
- `default-constructor`, `copy-constructor`, `const-copy-constructor`,
  `destructor`, `deleting-destructor`, `copy-assignment`, and
  `const-copy-assignment`;
- `result-temporary`, `static-target`, `branch-target`, `default-target`, and
  `false-target`.

Missing targets do not produce a relationship. These records have no edit
range. Relationships observed before a table is cleared remain valid even
when a later snapshot no longer has live body storage or an import target.

`Q` and `Y` belong to their preceding `M`. CPU IDs use compiler option spelling,
for example `686` or `x86-64`. Primitive IDs and encoded data types remain
compiler-specific. The table supplies target sizes, signedness, and alignment
without assuming the compiler host's ABI. Empty size/alignment means unknown
or inapplicable. Fixed-string storage bytes describe a character unit; actual
declaration length is in `T`. User layouts are in `U` and field snapshots.
Retain context per module because an invocation can change language modes.

## Constants, AST payloads, and operations

`C` domains are `symbol`, `node`, and `expression`, with independent ID spaces.
Value kinds are:

- `signed` and `unsigned`: exact decimal integers;
- `float64-bits`: `0x` followed by 16 IEEE hexadecimal digits, using the
  compiler's DOUBLE value storage, including widened SINGLE values;
- `bytes`: two hexadecimal digits per decoded byte;
- `wide-units`: eight digits per decoded compiler wide unit.

Embedded NULs and negative floating zero are retained. Empty strings have
empty payloads. The host floating-bit helper handles host word order; declared
data type determines target representation. Ordinary variables and expressions
without a compiler-known constant do not acquire guessed values. Values for
adjacent duplicate expressions are staged until their final expression ID is
settled. Compact mode omits value records.

Every `N` has a `K` node `kind`. Names cover all current AST classes, including
assignment, binary/unary operator, conversion, call, construction, argument,
constant, variable, field, index, dereference, branch, jump-table, sequence,
memory, stack, initializer families, scope families, checks, runtime-macro,
unicode-index, literal-text, assembly, and debug. Unrecognized classes use
`unknown`. Payload properties include `vector-width`, `byte-offset`,
`index-scale`, `bytes`, `fill-byte`, `element-count`, `array-initializer`,
`result-edge`, `text`, `conversion`, `float-narrowing`, and `const-conversion`.
Conversion flags are 0/1 and are never misread as raw operator IDs.

`call-kind` is `direct`, `runtime`, `indirect`, or `virtual`. `argument-count`
is the lowered argument count. Virtual calls preserve the selected method in
`static-target`, even though their lowered AST calls a procedure-pointer
signature. This does not claim which runtime override executes. Ordinary
procedure-pointer calls have no guessed static target. Argument `passing-mode`
is an explicit override or `default`, which refers to its exact formal.
`branch-kind`, `memory-operation`, `stack-operation`, and `macro-operation`
describe their corresponding compiler operations; unsupported operations use
`unknown`.

Address-of nodes have no branch target. Their operator number is initialized,
but the unused extra-operand slot can retain a recycled AST node's data. The
exporter reads branch labels only from node classes that initialize that slot.

Schema 20 also retains initialized operator options, assignment initialization,
result-load and literal-suffix flags, and initializer scope offsets/byte counts.
Natural alignment and requested packing are separate symbol properties. Formal
descriptor types, argument register classification, finalized aggregate return
classification, vtable/RTTI ownership, procedure status/priority, and declared
label roles are preserved as properties and relationships.

Full models add optional `K symbol <id> declared-field-count <count>` for
completed TYPE/UNION layouts. The count includes source FIELD symbols whose
actual owner is that aggregate, including promoted anonymous members. It does
not include inherited fields, static variables, methods, hidden base storage
or compiler-created dynamic-array descriptors. An unfinished snapshot has no
count receipt; an absent receipt means unknown, not zero.

Each FIELD also has optional `K symbol <id> field-array-rank <rank>`: zero for
a scalar, -1 for an unspecified descriptor rank, or 1 through 8 for an array.
This distinguishes a scalar from missing `A` rows. Readers that require these
facts must compare counts with the complete source FIELD group and ranks with
the retained array records. Older readers may ignore these additive properties;
older producers may omit them. Bindings-only and expressions-only exports omit
both properties. No record layout, schema number, language behavior or emitted
instruction changes.

CALL auxiliary trees use `copyback`, `profile-begin`, and `profile-end` N edges.
Their parent is a node. `auxiliary-ordinal` records action order, and each
copyback destination has a `copyback-temporary` relationship to its source
temporary. `copyback-count` records the exact number, including zero. These
describe deferred compiler actions without fabricating source call nodes.

ASM rows preserve the compiler's ordered text and bound-symbol tokens. Registers
and assembler-local labels remain text. Assembly effects remain explicitly
unknown for memory, registers, and control; no instruction analysis is implied.

DCL occurrences preserve named prototype formals, procedure prototypes and
definitions including constructors/destructors/operators, and implicit source
variables. A name may be empty for an unnameable special procedure. Occurrence
identity is distinct from symbol allocation identity. A formal's preserved
written name can supply T's name when the compiler intentionally discarded its
internal prototype name.

CTX/OPT snapshots contain the compiler option, language-default, and
literal/feature-policy fields listed by their capability contract. AST nodes
retain the context at construction,
including through cloning. USE connects node and declaration identities to
those snapshots. A later snapshot never retroactively changes an earlier
declaration or node. Rolled-back parse attempts discard their context records.
`complete-effective-contexts` explicitly promises all 65 fixed keys in current
full snapshots. Reduced modes mark it unavailable. The reader rejects every
missing required key, unknown keys and foreign OPTION occurrence statements
even if the record totals have been repaired. Older producers without this
promise retain their documented optional-key behavior.
Full models add optional `OPT <context> language-policy remkeyword-active <flag>`.
The flag is one while the native REM keyword remains installed, and zero after
an accepted `OPTION NOKEYWORD REM` removes that keyword from the lookup hash.
The removal invalidates the option snapshot even though `FBOPTION` is unchanged.
Keyword installation and this observation reset for each module. No symbol
lookup scratch, AST ownership or native pointers are retained by the observer.
Older models may omit the key; a consumer needing REM comment boundaries must
treat that absence as unknown. `language-default escapestr` separately supplies
the committed string escape mode. These facts do not parse documentation tags.
These records describe effective configuration. File, include, and expansion
contexts use the separate provenance records below. The exported compiler facts
do not claim to form a complete source expression graph.

`J` preserves normalized unsigned jump-table value/label pairs. Interpret
`jump-bias` and `jump-span` in the selector's target integer representation to
recover source case values. Label IDs and default targets are compiler-resolved.

Symbol properties include `alignment`, `bit-position`, `bit-width`, and
`array-elements`. Define properties include `macro-kind` (`text`, `tokens`, or
`callback`), `macro-argument-count`, `macro-argless`, and `macro-flags`.
`Z` kinds are `parameter`, `parameter-reference`, `stringify-reference`, `text`,
and `wide-text`. Parameter ordinals and reference values use zero-based
parameter numbering. Replacement tokens have their own zero-based ordinals.
Wide text has eight hexadecimal digits per compiler wide unit. Replacement
text is retained preprocessor text, not an evaluated literal. Callbacks are
identified without invoking them. `#undef` history is retained while inactive
definitions are not invented. Macro declarations have `B` records; this is not
a complete macro invocation/expansion graph.

`N` parent IDs for `root` edges refer to procedure or initializer-owner symbols;
`left` and `right` parents refer to nodes. Raw node classes, operators, types,
attributes, and offsets are compiler-specific. Stable conceptual operator
codes provide a tooling vocabulary. Operator kind is `builtin`, `overloaded`,
or `none`; `none` has an empty code. Unknown operations remain `none` rather
than being guessed from numeric fields.

For a BYREF overloaded index result, the `E` operator concept and selected
symbol identify the index call through its implicit result dereference. The
raw AST class and value dtype still describe that dereference. The `N` tree
keeps both nodes unchanged. Explicit dereferences and ordinary BYREF function
results do not acquire the overloaded index concept.

The vocabulary includes assignment and arithmetic (`add`, `subtract`,
`multiply`, `divide`, `integer-divide`, `modulo`, `power`), bit/logical operators
(`and`, `or`, `logical-and`, `logical-or`, `xor`, `equivalence`, `implication`,
`shift-left`, `shift-right`), their `-assign` forms, comparisons (`equal`,
`not-equal`, `greater-than`, `less-than`, `greater-or-equal`, `less-or-equal`,
`identity-test`), unary operations (`not`, `logical-not`, `unary-plus`, `negate`,
`address-of`, `dereference`), `index`, `member-access`, `cast`,
`convert-to-integer`, `convert-to-float`, `convert-to-boolean`,
`convert-to-signed`, `convert-to-unsigned`, `concatenate`, `concatenate-assign`,
`allocate`, `allocate-array`, `deallocate`, `deallocate-array`, `length`,
`iterator-initialize`, `iterator-step`, and `iterator-next`. Math codes include
`absolute-value`, `sign`, `sine`, `arcsine`, `cosine`, `arccosine`, `tangent`,
`arctangent`, `arctangent2`, `square-root`, `reciprocal-square-root`, `reciprocal`,
`logarithm`, `exponential`, `floor`, `truncate`, and `fractional-part`.

`O` preserves resolved binary, unary, assignment, math, and conversion
operations at their written operator tokens. A folded `1 + 2` can have an `E`
with `none` and a `C` value of 3, while `O` identifies its addition. Overloads
carry their exact procedure ID; builtins have target zero. Operator tokens are
not identifier bindings or editable spellings of generated callees. They must
not become procedure rename occurrences. `E` and `N` continue to describe
completed typed results and AST operations, respectively.

## Bindings, implicit calls, and source ranges

`B` roles are `declaration` and `reference`. Routes include variables, fields,
WITH members, named procedures and exact overload/address selections, types,
unions, enums and elements, typedefs, constants, namespaces and qualifiers,
USING targets, macro declarations, REDIM declarations/references, and labels.
For constructor syntax such as `WrittenType(...)`, the type or typedef token is
a reference to that exact symbol; the generated constructor remains an `I`
relationship rather than an invented callee-token binding.
Label targets include direct GOTO/GOSUB/RETURN, ON lists, numeric IF branches,
error-handler targets, and RESTORE. Assembly names resolved as variables,
constants, procedures, or labels have bindings. Assembly keywords and local
assembler names do not acquire guessed targets. A call through a procedure
pointer binds its written variable, not an invented concrete callee.

`I` kinds are `default-constructor`, `initializer-constructor`, `new-constructor`,
`destructor-call`, `argument-constructor`, `temporary-destructor`,
`scope-exit-destructor`, `delete-destructor`, `return-constructor`, and
`redim-constructor` (schema 27).
They identify exact compiler-selected UDT procedures, not written callee tokens.
Their opaque `sig2` signature uses explicit formal mode, optional flag, array
rank, data type, and subtype identity, excluding the implicit instance parameter.

A CALL with `call-kind=virtual` always has one `static-target` relation to the
selected source procedure in the same module. Its raw N symbol describes the
dispatch signature and must not replace that source identity. The relation is
required even for generated operator CALLs without a written source binding.
Relations on nonvirtual/non-CALL nodes, duplicate selections and nonprocedure
targets are contradictory facts. The selected source method does not prove
which override will execute at runtime.

Default/initializer/destructor selections are anchored to variable, field, or
optional parameter declarations. NEW is anchored to its written type. Argument
construction belongs to the exact selected formal and actual expression;
retained argument locations survive overload selection and are released with
pending arguments. Conversion-created temporaries retain that verified range.
Return construction belongs to the result UDT and return expression. DELETE
uses its keyword and pointee type. Temporary cleanup uses a verified physical
completed expression range, including IIF and WITH lifetimes; scope-exit cleanup
uses the verified GOTO/RETURN/EXIT/CONTINUE keyword and exact departing local.
Macro/remapped or unverified temporary/scope-exit ranges are omitted. Non-UDT
cleanup and operations without a concrete UDT procedure are omitted.

### Constructor-selection observations

Full models also emit counted `K` properties for constructor choices that must
survive lowering even when the choice has no safe `I` source range. An
`implicit-construction-inputs` `CAP` record reports whether this property
family is available for each module.

For an implicit constructor, the property is named
`construction-observation:<ordinal>` and is attached to the compiler-selected
owner symbol. Its logical value contains the selected procedure symbol
ID, owning UDT symbol ID, constructor kind, statement ID, source-context ID, and
macro identity (zero when none is recorded). The module closure is a
`construction-observation-count:<module>` property whose value is the number
of observations. Ordinals start at one and must form a complete sequence up to
that count. In the default `FBCSEMB1` transport, the value is encoded
as a tuple in the existing `K` record. The shared codec reconstructs its
tab-delimited logical value; `-semantic-model-text` exposes the same facts
as escaped TSV for inspection. Consumers must decode the transport before
validating property components.

For a written `TYPE(...)`-style temporary construction, the property is named
`temporary-construction:<ordinal>` and is attached to the result UDT. Its value
contains the selected procedure symbol ID, statement ID, source-context ID,
and macro identity. The matching `temporary-construction-count:<module>` and
`temporary-construction-inputs` capability provide the same closure check. A
`LOC` attachment with role `temporary-construction:<ordinal>` may identify the
physical expression context, but the property itself does not name an editable
callee token.

These properties complement, rather than replace, `I`: use a physical `I`
range for source navigation or edit locations, and use the counted properties
to compare compiler-selected construction behavior across validation passes.
Consumers must reject duplicate, provisional, malformed, or incomplete
observation sets and must not infer source locations from statement IDs.

The `redim-constructor-selections` capability advertises REDIM coverage only
in full mode. Older producers can advertise `implicit-construction-inputs`
without this extension; consumers must require the new capability before
treating the absence of REDIM observations as meaningful.

REDIM construction records the constructor actually selected by the array
runtime lowering helper, after a source REDIM tree is successfully built. The
same selection applies to runtime-bounded declarations, local STATIC arrays,
REDIM PRESERVE, fields and BYDESC parameters. Generated dynamic-field setup
does not invent an additional written REDIM. Scalar and destructor-only
elements have no constructor selection. This is a selected callback, not proof
that allocation succeeds or that any element is constructed: conditional and
empty-bound operations retain their selection.

With `implicit-construction-inputs`, each REDIM also has a
`construction-observation:<ordinal>` property containing the selected procedure,
element type, kind, statement, source context and optional macro invocation.
The statement and source context must be nonzero and agree. Module closure
counts, native identities and retained `I`/macro selections validate completeness.
Compact modes mark this capability unavailable and omit these observations.

All source ranges use one-based lines and zero-based UTF-16 columns, with an
exclusive end. A physical flag of 1 is required before editor projection.
Macro expansion, logical #line remapping, cross-file expressions, or failed
physical bounds make ranges informational. After #line, the logical filename
is kept separate from the opened physical file. Empty/reversed spans are
omitted. No I/H/O relationship implies an editable generated callee.

The bounded physical-line reader handles unmarked text and BOM-marked UTF-8,
UTF-16LE/BE, and UTF-32LE/BE. Supplementary characters use two editor columns.
Checks use complete physical lines rather than truncated diagnostic excerpts,
and a physical line cursor independent of logical #line reuse. Explicitly
malformed encoded lines and oversized lines fail closed.

Adjacent identical E facts are written once. Later parser-known operator
concepts can replace the same staged AST result without changing its ID.
Different ranges, types, identities, values, or intervening records stay
separate. Repeated binary chains retain each completed prefix before subsequent
folding. For cursor lookup, prefer the narrowest physical range; exact selections
must match exactly. Compiler-generated details are not a complete source graph.
Repeated includes can retain identical spans with contradictory types under
different contexts. Source-only consumers must withhold ambiguous facts.

## Source revisions and occurrences

`FILE` describes bytes from the actual CRT stream opened by the compiler. The
observer hashes from the beginning, including any BOM, restores the stream
position, and verifies metadata and bytes again before the compiler closes it.
SHA-256 is lowercase hexadecimal. Encoding is `unmarked-bytes`, `utf-8-bom`,
`utf-16le`, `utf-16be`, `utf-32le`, or `utf-32be`; it describes the compiler's
selected decoder, not a conversion of the captured bytes. Nonregular streams
have kind `stream`, an empty digest, and zero byte count.

Each successful source open has a distinct `SRC` occurrence, even when the
path was opened before. Kinds are `module`, `include`, and `preinclude`. Root
contexts have no parent; nested contexts identify the active includer and its
actual depth. The requested path preserves include spelling, while `FILE`
identifies the opened path. A directive range is absent when no source token
supplied the open, such as a command-line preinclude. Each context closes with
one `SRE`: `verified`, `unverified-stream`, or `changed-or-unreadable`. A changed
or unreadable revision prevents successful publication.

`INC` retains attempted include outcomes: `opened`, `include-once`,
`pragma-once`, `not-found`, `open-failed`, or `depth-limit`. Skipped and failed
attempts do not create successful source contexts or dependencies. `MAP`
records an observed `#line` directive's logical line and filename, together
with its directive range. It does not make synthesized locations editable.

For a macro-expanded include, full models can retain the invoking macro name
in `INC` as a noneditable origin with physical flag zero. This anchor is not a
literal filename range or the opened child's `SRC` directive range. Compact
expression models omit it when the macro invocation graph is unavailable.

`ORIG` associates a node, declaration occurrence, expression, or binding with
its source context. Binding identities are their file-wide record ordinals,
starting at one. Node and declaration origins are absent in expression mode,
which retains expression origins. A source context and a physical range do
not establish freshness: before editing, consumers must verify the current
file bytes against the captured digest and reject unverified streams. The
independent reader's `validate_source_revisions()` provides this check. Its
per-operation source cache is keyed by resolved path, byte count, and SHA-256,
so repeated occurrences do not cause repeated reads. The cache is discarded
after each validation operation; a later operation observes the filesystem
again rather than trusting retained bytes.

The reader checks that each origin belongs to its subject's module. Binding,
declaration, and expression origins must also agree with their recorded
statement occurrence, when present. Their physical attachments must retain
that same origin. Equal bytes or identical coordinates in another module or
repeated include do not establish ownership.

## Physical coordinate attachments

`LOC` links an observed source subject to the original opened source context,
independently of its logical filename and line number. Physical lines are
one-based, columns count UTF-16 units from zero, and the end is exclusive.
Byte offsets are zero-based and include the original BOM. `mapped` means both
boundaries were resolved against the compiler's open binary handle with the
captured encoding; `unverified` retains observed positions with byte offsets
-1. Malformed sequences, unprovable boundaries, unavailable streams, or source
line limits cannot become successful byte mappings.

Domains include `binding`, `declaration`, `expression`, `conditional`,
`conditional-end`, `defined-probe`, `macro-attempt`, `macro-argument`,
`macro-lifetime`, `source-context`, `include`, and `remap`. A `macro-argument`
uses role `formal-N` for its canonical formal. Other current roles are `range`,
`name`, `directive`, and `include`. Remap identities remain distinct when a
logical line and filename are reused.

The physical cursor advances when input characters are consumed, including
lookahead, rather than when the parser later consumes EOL tokens. CRLF, CR,
and LF each advance one line. Replacement and EVAL text do not advance the
original-file cursor, and their token subjects do not acquire invented physical
attachments. A physical enclosing source range can still contain written macro
invocations; that describes the original input extent, not expanded text.

Coordinate lookup temporarily reads the already-open handle, restores its
position, and supports unmarked UTF-8-compatible bytes plus all five BOM
encodings. It never replaces the observed revision with a pathname reopen.
Projection must still pass source freshness and existing edit-eligibility
checks. `LOC` preserves remapped origin without making the logical location
editable. The independent reader's `validate_physical_locations()` checks the
current revision, encoding boundaries, byte offsets, and UTF-16 coordinates.
It collects requested offsets by verified byte revision and encoding and
decodes them in ascending order, avoiding a full prefix decode for every
attachment. `plan_edits()` builds on
that gate for exact mapped binding, declaration, or expression subjects. It
rejects stale, missing, noneditable, empty,
overlapping, encoding-invalid, or oversized replacements and returns proposed
bytes and digests without writing a source file. A consumer must recheck the
expected digest immediately before its own atomic replacement.

Unmarked source can contain legacy bytes on lines without mapped attachments.
Malformed unqueried lines in wide encodings likewise do not invalidate later
mapped lines. Line endings are found in aligned encoded units, then each line
carrying mapped boundaries is strictly checked in full, including a malformed
suffix after its last requested boundary and the producer's line-size limit.
Repeated opens of the same byte revision share coordinate decoding while
retaining distinct source owners.

Edit planning requires an `END` transaction. Allowing `RECOVERY` during reading
does not authorize edits: provisional facts still require a consumer's primary
parser and error-region reconciliation. An unmatched statement with no consumed
endpoint retains its observed opening point without a physical range. Empty
physical spans remain invalid for ordinary written records.

Procedure declaration records can describe a complete header while a `LOC`
retains its observed opening token. That attachment must lie within the written
header; it is not permission to replace the entire header using token offsets.

A physical source line is indexed up to 16,777,216 bytes. A larger or malformed
line yields an unverified attachment, retaining explicit uncertainty instead
of a fabricated offset.

## Conditional preprocessing

`PPB` begins each observed `#IF`, `#IFDEF`, `#IFNDEF`, `#ELSEIF`,
`#ELSEIFDEF`, `#ELSEIFNDEF`, or `#ELSE` branch. The first branch's identity is
also the group identity. Ordinals start at zero; successors retain the group
and lexical parent branch. Source contexts distinguish repeated includes.
Configuration identities describe the state before evaluating the directive;
they are zero in expression and binding modes, which omit configuration records.

`PPD` separates evaluation from selection. `evaluated` has the compiler's
normalized Boolean result, including an evaluated but unselected `#ELSEIF`.
`unconditional` describes `#ELSE` without inventing a condition value.
`parent-inactive` describes directives scanned inside an inactive ancestor:
their expressions and names were not evaluated. `invalid` retains error
recovery without claiming a valid condition result. The observer never
reevaluates a condition or invokes its callbacks. `PPE` closes the group at
the actual `#ENDIF`; a normal complete model requires every group to close
and every branch to have exactly one decision. Recovery may retain an unfinished
group and remains provisional.

`PPT` records the selected symbol, or its absence, from an actual `DEFINED()`
or conditional defined-name query. The spelling is the first written identifier
token; the range can include qualifiers. A branch identity of zero describes a
query outside a conditional group, such as `#ASSERT DEFINED(...)`. Expression
mode has no symbol inventory and uses zero symbol IDs even for successful
queries. Inactive nested directives have no invented query records.

`PPS` marks source text skipped by the inactive scanner. Its start is the next
whole line after the condition, including whitespace and continuations, and
its exclusive end is the `#` of the directive which resumes processing. Nested
directives in that region still have branch events, without declarations or
overload selections for their inactive bodies. Empty or generated regions
without a source extent have no fabricated physical span. Generated directive
and condition locations can retain a logical point with equal start/end
coordinates; this is permitted only when their physical flag is zero.
The inactive scanner does not validate nested branch syntax. Its events may
therefore retain duplicate `#ELSE` directives or an `#ELSEIF` after `#ELSE`,
all marked `parent-inactive`; readers must not impose active-branch grammar on
that accepted skipped text.

Observation storage supports up to 65,536 nested conditional groups, including
inactive nesting beyond the parser's active-depth limit. Exceeding that export
limit fails publication without changing the parser's preprocessing decisions.

## Macro definitions and expansions

`MD` snapshots the selected definition while its data is alive. It has a
separate identity from the symbol inventory so expression mode can retain
complete macro provenance with zero symbol and configuration IDs. Kinds are
`text`, `tokens`, `define-callback`, and `macro-callback`. `MT` retains formal
names, replacement tokens, parameter/stringify references, and observed `##`
boundaries. Its token kinds match the `Z` vocabulary; parameter ordinals and
replacement ordinals are separate sequences starting at zero. A callback
definition has no fabricated replacement body. Snapshots are immutable;
undefining and defining the same name again creates a distinct definition.

`ML` observes `define`, `identical`, `undef`, `undef-missing`, or
`definition-rejected`. Successful identical definitions retain the selected
definition rather than inventing a replacement. A missing undef has no target.
Initial built-in or command-line definitions are snapshotted when selected;
that observation does not claim a source declaration location.

`MI` describes an attempt to load a selected macro. Parent relations distinguish
`root`, `replacement`, `argument`, and `callback`; phase distinguishes normal
source, inactive scanning, and preprocessor evaluation. The token's origin is
captured before consuming its identifier because that token can exhaust an
older replacement. Independent observation frames follow actual replacement
lengths; they never alter the compiler's recursion stack.

`MA` maps each effective argument to its canonical formal, including variadic
tails and empty/missing slots. Text is observed after the loader's trimming and
before callbacks or substitution. Source ranges describe observed argument
tokens, with an explicit absence flag for a missing slot. `MS` partitions the
actual replacement into ordered `text`, `parameter`, `stringify`, `callback`,
`definition-text`, or `restored-delimiter` pieces. Offsets and lengths use the
replacement's units. Parameter and stringify pieces identify the exact
definition token and formal. The paste-before marker and adjacent piece offsets
retain token-pasting provenance without resolving the resulting identifier again.

`MC` records the return value from the one callback invocation the compiler
performed. `ME` records the actual text prepended to the lexer, before mixing
in the caller's remaining input. Outcomes distinguish `expanded`, `not-invoked`,
`unsupported`, `recursive`, `failed`, and `recovered`. An empty successful
replacement remains an expansion; a macro name passed without required
parentheses remains unexpanded. Suppressed or failed attempts do not become
ordinary source calls. Recovery is provisional, and a successful completeness
footer cannot advertise a macro failure.

The `bytes` unit kind uses the normal byte-safe field encoding. `wide-units`
uses eight uppercase hexadecimal digits per code unit from the compiler's
wide lexer buffer, independently of the target's runtime wchar representation.
Readers must validate output lengths, piece ordering and coverage, formal
mapping, and actual parameter/stringify text, with no implicit byte-to-Unicode
conversion.

`MR` links actual expansion origins to bindings, declarations, expressions,
conditional directives, defined-name probes, and macro arguments. Expression
`token-N` roles come from consumed tokens, including expanded operators between
physical operands; they are not inferred from overlapping source ranges.
Generated declaration names without an extent can link their selected `symbol`
with a `declaration-ID` role while omitting a fabricated binding range. All
these links preserve nonphysical editing policy. Definition and token-history
storage are each bounded at 1,048,576 entries per module; overflow fails export
publication without changing macro evaluation.

## Dependencies, limits, and tests

Sidecars are staged in a private directory beside their destination. The
compiler checks writes, flush, close, and final replacement before publication.
An output path cannot alias a source, include, preinclude, object/library input,
or requested compiler artifact. File identities detect hardlinks; existing
destination symlinks, devices, directories, and FIFOs are rejected. Protection
continues when the public dependency list reaches its limit.

An interrupted invocation leaves the destination untouched. A transport or
publication failure reports a compiler error and preserves existing output.
Ordinary parser errors retain the previous incomplete/recovery output contract;
consumers still require the invocation result and the appropriate footer.

`D` paths are unique normalized opened source paths in read order, including
root modules, successful includes, and preincludes. Unopened paths and inactive
includes are not dependencies. At 5,000 paths, dependency completeness becomes
zero; consumers validating source-backed facts must not treat omissions as
unrelated files. Root modules remain M records only when their stage commits.

The exporter stages complete records in a 4 MiB memory window. A single
larger record can grow the window. Completed windows spill to one private
journal beside the output. The last expression remains in memory until
the parser finishes refining it. A successful module copies only its own
journal prefix and remaining window to the staged output. A restart or
failed module discards both and rolls back the string dictionary. The
journal is reused between modules and removed at close. Allow temporary
disk space for the largest module in addition to the staged sidecar.

Each module is limited to 1.75 GiB of staged records, symbols to one million per module,
model-wide symbol identity IDs to 4,718,592 per model, nodes to 4,718,592 per
model, expressions/bindings/implicit calls to one million per model, and details
to 83,886,080 per model. The strict linter and independent reader default to a
1.75 GiB complete-sidecar ceiling, separate from the per-module staging limit.
Allocation or record/buffer exhaustion invalidates the
model instead of writing END. Call signatures and literal unit counts also have
bounds. Dependency exhaustion alone writes the explicit incomplete-list flag.
Compiler modules are serial and exporter state is process-local, not thread-safe.
Parallel jobs require distinct output paths.

The independent reader applies configurable limits to sidecar bytes, individual
record bytes, record count, source bytes per file, aggregate cached source
bytes, edit count, and planned output bytes.
`build_scripts/validate-compiler-semantic-model.py` provides the same bounded
validation as a command-line entry point, with optional source and physical
location verification and text or JSON status.

Run `make compiler-semantic-model-test` for the dedicated suite. Its independent
reader checks shapes, identities, references, ranges, escaping, and totals.
Fixtures exercise each record family and positive/negative semantics across
GCC, Clang, and LLVM emission. The suite covers layouts, arrays, signatures,
overloads, pointers, virtual dispatch, values, operators, macros, cleanup,
retries, rollback, recovery, encodings, dependency limits, and pool reuse. It
rejects guessed callees, fixed runtime bounds, invented values, editable macro
or remapped facts, inactive definitions, and false completion. The historical
`compiler-semantic-model-smoke` target remains available.

The runner accepts `--backend` and `--test` to select emission backends and
individual test methods. It creates private temporary artifacts and includes
a native behavior comparison with export disabled, full, and compact.

The reader also checks completed metadata independently of footer counts:
every symbol needs a type snapshot or a canonical replacement, procedures
need complete parameter signatures, types/scopes need layouts, and named
constants need values. Each module needs a target context and a primitive
type table with every current datatype slot. Canonical replacements must be
acyclic, and AST child edges must refer to an earlier parent without duplicating
its left or right child. Preliminary procedure headers and ordinary symbols both reset
their allocation identity when reusing a pool slot. A method's procedure-pointer
signature exposes THIS as an explicit parameter; only the method's own THIS
has ordinal -1 and the implicit-instance flag. XMMWORD is an internal register
type without a source scalar alignment, so its primitive alignment is empty.
Repeated procedure-pointer signatures can expose parameter bindings before
the compiler reuses an existing signature. The unused preliminary header and
its formals receive canonical-symbol relationships to that selected signature
and its corresponding formals. Their unfinished ABI metadata is not exported.

With the OMA runner in `local_build_scripts/`, run
`make compiler-semantic-corpus-test` to export the maintained OMA native
programs with GCC, LLVM, and Clang. The corpus runner freezes the compiler,
headers, BASIC inputs, and independent validator, validates each full/compact model and physical range,
checks every translation unit and dependency, and compares full/compact expression
facts. It also requires byte-identical backend emission with export disabled,
full, and compact. This is an emission and semantic audit, not a gameplay test.
For retained artifacts, run `local_build_scripts/test-compiler-semantic-corpus.py`
with `--fbc bin/fbc --output <new-directory>`; `--backend` and `--program` select
smaller runs.

The runners also accept `--backend gas64` for x86-64 assembly and `--backend gas`
for x86 assembly. The compiler-source runner requires a matching Make target,
for example `--backend gas --target-triplet i686-linux-gnu`. The fixture and OMA
runners select the x86 target for gas emission without requiring 32-bit linking.
Frozen self and corpus audits copy the reader's complete Python module closure,
not only `sidecar.py`, so retained validation remains importable without the
live source tree.

Run `make compiler-semantic-self-test` for the same audit against every module
selected by the native compiler build. This extended target freezes the
compiler sources, public headers, Make modules, compiler binary, and validator.
It reads the source list and flags from the frozen Make graph rather than
maintaining a separate module list. GCC, LLVM, and Clang each run with export
disabled, full export, and compact export. Cases use distinct backend source
trees so parallel jobs cannot overwrite emitted files.

For retained evidence:

```sh
python3 build_scripts/test-compiler-semantic-self.py --fbc bin/fbc \
    --output out/compiler-semantic-self --compress-artifacts
```

`--unit symbols/symb-proc.bas` selects a native module, `--backend` selects
backends, and `--jobs` bounds concurrent cases. `--target-triplet` selects other
host policies through Make, including modules omitted from the native graph.
The Make target accepts these options in `COMPILER_SEMANTIC_SELF_FLAGS`.
The runner retains exact
commands, input hashes, mode hashes, sidecars, and per-case results. Compressed
artifacts preserve their original bytes. This checks the native build's active
source branches; other host policies and inactive preprocessor branches need
separate target coverage. The audit emits code and does not link a new compiler.

## Consumer migration

Schema 27 is the current format. It includes the metadata and detail count
introduced by schema 19, stable operator concepts and configuration/source
provenance from later versions, compiler-selected preprocessor facts, and the
macro expansion graph, source constructs, source/AST associations, access roles,
argument default origins, explicit capability coverage, normalized types,
and procedure evaluation/control-flow phases. Readers must explicitly support the schema they accept
and reject unknown versions. Raw encodings require knowledge of the
corresponding compiler family; stable labels, relationships, and target type
facts reduce that dependency.

Fblint was the initial consumer for undeclared-name and variable-type checks.
Existing data-flow and safety checks are consumer policy, not sidecar behavior.
A linter's suppression directives, unused-suppression accounting, project rule
configuration, path policy, and JSON or SARIF rendering are also consumer
responsibilities. The compiler supplies exact source identity, configuration,
diagnostic, capability, and location facts needed to implement those policies;
it does not embed one consumer's rule language in FBCSEM.
A consumer adopting schema 27 must validate it before using compiler facts as
authoritative, and must continue treating recovery output as provisional.
The complete ownership audit is recorded in
`doc/compiler-semantic-foundation-audit.md`.

## Normalized types and procedure flow

`NT` is a full-model type snapshot for a `symbol`, `node`, or `expression`
subject. Its current role is `value`. Primitive names use the `Y` vocabulary;
the nominal symbol ID preserves distinct aggregate, enum, and procedure types.
Const bits run from the current value at position zero through each pointer
dereference. There are exactly pointer-depth plus one bits. Storage width is
empty when unknown, and pointer width follows the selected target. Symbol
snapshots may repeat as forward declarations become complete; the latest
snapshot applies, matching `T` metadata. Expression and node subjects have
one snapshot. All `NT` records contribute to the detail count.

`normalized-type-closure` is available only in full models. It requires one
normalized type for each valid native `T`, `N` and `E` snapshot. The invalid
datatype sentinel has no `NT`. A symbol `NT` belongs to its following `T`;
node/expression snapshots belong to their preceding native record. Parser
receipts may occur before the delayed expression `NT`. Readers check the
native base/nominal type, pointer count, const/reference bits and mangling
modifier at that capture point. Pointer storage must equal the module's target
width. Missing, duplicated, foreign or contradictory pairs are rejected.
Older producers without this capability do not promise complete `NT` coverage.

The same capability supplies five global-namespace
`mangling-modifier-definition:<ordinal>` properties, numbered from zero. Each
value contains the native/selected-ABI primitive ID and its stable mangling
meaning: `c-long`, `c-unsigned-long`, `c-char`, `c-bool` or `c-va-list`.
`NT` retains the classifier's primitive name in its last field for compatibility.
That name is not a source type: the mangler uses the `integer` slot for C long
and the `zstring` slot for C char. These definitions provide the meaning without
requiring a consumer to reconstruct private compiler enums. The independent
reader exposes the per-module dictionary as `mangling_modifiers` and requires
the complete, unique vocabulary.

A fixed-string variable, array element or field supplies its initialized
storage length to its expression and node snapshots. An unavailable length
stays empty. A pointer to a fixed string still reports the pointer's width.
The exporter reads only the selected symbol's common header for this length;
it does not inspect an inactive AST or symbol payload.
ZSTRING and WSTRING `NT` widths describe their primitive code units; `T` retains
the selected variable or field's complete storage width. Accepted primitive
layout observations additionally retain the written bound and type spelling.

### Named symbol flags and primitive policy

Full models advertise `named-symbol-flags` and `primitive-type-policy`.
Bindings-only and expression-only models mark both unavailable and omit
their properties. These extensions use existing `K` records and do not change
schema 27 or either transport's record layout.

The module's global namespace owns the flag dictionary:

| Property | Decoded value fields |
| --- | --- |
| `named-flag-contract` | `1` |
| `flag-definition:<ordinal>` | group, stable name, native unsigned 32-bit mask, applicable symbol classes or `*` |
| `flag-definition-count` | number of definitions |
| `return-method-definition:<ordinal>` | native enum value, stable name |
| `aggregate-return-definition:<ordinal>` | native enum value, stable name |
| `named-flag-counts:<module>` | common symbol, aggregate and procedure-status snapshot counts |

Dictionary ordinals start at zero. Contract 1 defines 100 named flags in
`attributes`, `procedure-attributes`, `status`, `aggregate-options` and
`procedure-status`. The public names and class applicability are stable;
consumers obtain the current native masks from the dictionary. A mask has
one bit, and two definitions cannot apply to the same bit and symbol class
within a group. Aggregate classes use `type` for both structs and unions.

Each `T` is immediately followed by `symbol-flags:<ordinal>` on that symbol.
Its six fields are attribute names and unmapped bits, procedure-attribute
names and unmapped bits, then status names and unmapped bits. Each aggregate
`U` similarly has `aggregate-flags:<ordinal>` with option names and unmapped
bits. Each initialized `procedure-status` property has an adjacent
`procedure-flags:<ordinal>` with status names and unmapped bits. These three
ordinal sequences start at one independently per module. They describe the
adjacent native snapshot, including subsequent changes to the same symbol.

Names are comma-separated in dictionary order. Unmapped bits are canonical
unsigned decimal values, including zero. A reused status bit can mean
`temporary-lifetime` for a variable, `union-field` for a field, and
`procedure-emitted` for a procedure. A class-inapplicable bit remains unmapped;
it never acquires another class's meaning. The aggregate va_list type mask
is a nonboolean field and remains in the unmapped bits. None of these
observations mutates flags or implies source visibility, execution or effect.

Each `F` has an adjacent `return-method-kind` with `fpu`, `sse` or `default`.
Each initialized `aggregate-register-return` has an adjacent
`aggregate-register-return-kind` with `none`, `integer`, `integer-integer`,
`integer-float`, `float`, `float-integer` or `float-float`. The dictionaries
associate these names with the native enums. They retain the compiler's
classifier at capture; they do not describe final physical registers.

For every `Y`, the global namespace owns `primitive-type-policy:<Y type ID>`
with four fields: primitive name, native integer promotion rank, remapped
primitive name, and storage category. Categories are `none`, `boolean`,
`signed-N`/`unsigned-N` for N of 8, 16, 32, 64 or 128, and `float-32`/`float-64`.
This is the initialized target datatype table, including the actual WCHAR
remapping. `integer-promotion-policy` is `disabled-qb` in QB mode and
`rank-based` otherwise. These policy facts are separate from the selected
types already recorded on individual operations.

The independent reader requires complete dictionaries, class-correct
decoding, adjacent snapshot agreement, dense sequences, exact module closure
and one policy entry per primitive. It rejects invented names, overlapping
definitions, foreign owners, missing snapshots and false coverage claims
even when transport totals have been corrected.

### Procedure flow

`PH` observes a procedure's `pre-load` AST, with an emitted flag distinguishing
emitted and observed-only procedures. `NP` assigns each body node to that phase.
Symbol initializer and default-argument trees remain separate metadata trees,
identified by their `H` relationships. They are not procedure blocks.

`EV` records evaluation order under its condition: `always`, `argument`,
`profile-begin`, `call-target`, `profile-end`, `copyback`, `condition`, `true`,
`false`, or `result`. Assignment evaluates its right side before its destination
address. Conditional arms can share an ordinal because only one arm is taken.

Each `CB` currently owns one procedure root through `CN` ordinal zero. Block
ordinals follow the procedure list. `CL` maps a label to its defining block in
the same phase. `CE` either names the next block for `fallthrough`, or retains
a label for `label`, `conditional-label`, `case-label`, `default-label`, and
`subroutine-call`. Label transfers keep target block zero; consumers can resolve
them through `CL`. An indirect subroutine call may have label zero.
`unknown-indirect`, `unknown-assembly`, `subroutine-return`, and `procedure-exit`
keep both target and label zero. Assembly can retain a fallthrough edge while
also declaring unknown control effects. These observations are conservative
and do not claim that opaque or indirect targets are known.

`DI` retains an `error` or `warning` actually reported by the compiler in every
sidecar mode, including recovery. Its source and statement IDs are optional;
its path and line describe an informational point, not an editable range.
Procedure symbol IDs are absent in expression-only output. These records
contribute to the detail count in complete output and preserve the compiler's
message, detail, and custom text without parsing console output.

## Aggregate packing and native layout observations

Full models advertise `aggregate-packing-inputs` and `native-aggregate-layout`.
These observations separate the accepted source request, the argument passed
to the native type constructor, and its initialized packing policy. They also
retain the native field, anonymous-member and tail-padding decisions. The
observer copies decisions during the original operation. It does not run
layout again or infer a machine location from an early symbol offset.

All properties below belong to the module's global namespace. Each family has
an independent one-based module sequence, except insertion results, which use
their insertion's ID. Subject IDs refer to actual STRUCT/UNION symbols.

| Property | Decoded value fields |
| --- | --- |
| `aggregate-packing-input:<id>` | type, header statement/source/compound, FIELD present, expression or zero, folded native integer request or empty, coerced request, passed alignment, initialized packing, anonymous parent or zero |
| `aggregate-layout-begin:<id>` | type, passed alignment, initialized packing, union flag, anonymous parent or zero, observation statement/source/compound |
| `aggregate-layout-field:<id>` | parent, field, storage kind, alignment decision, applied padding, selected dtype/subtype, element bytes, original field offset, storage bytes, bit position/width, descriptor field or zero, parent offset/length/natural alignment afterward |
| `aggregate-layout-insert:<id>` | parent, inner type, alignment decision, old parent offset/length/natural alignment, insertion base offset, inner length/natural alignment, union flag |
| `aggregate-layout-promote:<id>` | insertion, member, old offset, new offset, new symbol-table owner, FIELD-class flag |
| `aggregate-layout-insert-result:<id>` | resulting parent offset/length/natural alignment, relocated member count |
| `aggregate-layout-end:<id>` | type, tail alignment decision, unpadded length, padded length, natural alignment, initialized packing |
| `aggregate-layout-snapshot:<id>` | type, natural alignment, initialized packing, length, unpadded length, native finalized flag, hidden base storage field or zero |
| `aggregate-layout-subject:<id>` | type, `created` or `preexisting`, last observed finalized flag, seven family counts |
| `aggregate-layout-counts:<module>` | seven family counts, subject count |

The seven counted families are packing input, creation, field, insertion,
promotion, completion and snapshot, in that order. Every native aggregate U
has one layout snapshot companion. Its values agree with that capture's T/U
and initialized alignment/finalization properties. An incomplete native type
can have a growing length while its finalized flag remains zero; that is not
a completed ABI layout. The hidden base storage field remains distinct from
the declared base type identified by U.

An alignment decision has eight fields: input offset, initialized packing,
input dtype/subtype, natural alignment, chosen alignment, reason and computed
padding. Reasons are `natural`, `packing`, `managed-descriptor` and `none`.
`none` has seven zero numeric fields and means the native calculation did not
take place. It does not describe an ANY-typed allocation. This occurs for a
shared bitfield unit, a logical dynamic-array field, and a union overlay.

Field storage kinds are `allocated`, `shared-bitfield` and `dynamic-alias`.
Storage bytes do not mean additional allocation for the latter two kinds.
Dynamic aliases select the actual descriptor FIELD that owns their storage.
Array element bytes and total storage bytes remain separate. The array
descriptor attribute applies to both VAR and FIELD symbols in the named flag
dictionary.

Bitfield container selection can consume computed padding by choosing a
smaller integer container. Applied padding and selected dtype/element width
therefore remain separate from the original alignment calculation. Natural
aggregate alignment follows the selected native container. Anonymous insertion
can relocate a field several times; the relocation sequence preserves each
intermediate offset rather than treating its first S as final layout.

FIELD=3 is coerced to 2 by the native parser. Negative requests and requests
larger than the target pointer width become zero. Other in-range requests
retain their native behavior, including non-power-of-two values. Anonymous
aggregates inherit the enclosing packing when the coerced request is zero,
including an explicitly written FIELD=0. QB supplies its native default of
one when the passed value is zero, except for the JS target. Absence, explicit
zero, coercion, inheritance and language defaults remain distinct facts.

Managed string and dynamic-array descriptors keep natural field alignment
under packing. A consumer must not derive every field's alignment from one
minimum of aggregate natural alignment and packing. The recorded decision
describes that native operation, not an unconditional runtime base address.

`created` means that native creation was observed in this module transaction.
`preexisting` does not invent a source declaration or earlier creation event.
Header contexts and expression IDs preserve source ownership; they supply no
new editing range. Generated types do not acquire a written FIELD request.
Inactive declarations have no request or layout creation event.

The independent reader validates initialized snapshots, request coercion,
language policy, field storage dispositions, actual offset changes, hidden
base storage, exact per-subject and module closure, and every native field
owned by an observed creation. Recounting a missing logical field does not
make its model complete. Each sequence and the subject set is bounded at one
million, with the ordinary staging bound still enforced. Rollback and module
reset release all owned hash keys and counters. Reduced modes mark both
capabilities unavailable and omit the family. The wire record layout and
schema 27 remain unchanged.

## Frontend procedure ABI snapshots

`frontend-procedure-abi` is available in full models. It supplies one
`frontend-procedure-abi:<ordinal>` K on each F's procedure and one
`frontend-parameter-abi:<ordinal>` K on each G's formal. The two module-local
ordinal sequences begin at one independently. Global-namespace
`frontend-abi-counts:<module>` closes them with procedure and formal counts.

The procedure value has six fields: state, source dtype/subtype, cached ABI
result dtype/subtype, and frontend result kind. State is `available`,
`pending-type`, `pending-layout` or `unavailable`. Available result kinds are
`value`, `byref` and `hidden`; unresolved states have an empty kind. `byref`
is the source BYREF result, while `hidden` is the native frontend's explicit
caller-result storage policy. C/LLVM can retain a frontend aggregate value
whose later backend ABI still selects hidden storage. These records do not
replace backend return decomposition.

The formal value has thirteen fields:

1. Procedure symbol ID.
2. Source ordinal, including -1 for an implicit instance formal.
3. State.
4. Source passing mode.
5. Source dtype.
6. Source subtype or zero.
7. Lowered frontend dtype or empty.
8. Lowered frontend subtype or empty.
9. Native frontend argument-slot bytes.
10. Native frontend register ordinal, including zero when unassigned there.
11. Actual descriptor type or zero.
12. Implicit-instance flag.
13. Classification or empty.

Available classifications are `value`, `implicit-reference`, `reference`
and `descriptor`. The production lowering helper maps nontrivial BYVAL values
to implicit references, explicit BYREF values to pointers and BYDESC formals
to their selected descriptor pointers. This observer passes only local output
variables to that readonly helper. It does not reselect an overload or change
a formal. A copied method callback can retain the raw instance attribute while
its G ordinal makes that argument explicit; the ABI instance flag follows G.

Unfinished by-value types use `pending-type` or `pending-layout`. A missing
BYDESC descriptor uses `pending-descriptor`. An invalid source type can be
`unavailable`. None of these states invents a lowered dtype/subtype or
classification. A VARARG marker instead has state and classification
`variadic`, no lowered value and zero slot bytes. It never reaches the native
helper's unsupported VARARG branch.

Slot bytes describe the frontend parameter policy, including pointer-size
rounding. They do not prove that those bytes occupy the final machine stack.
The frontend register ordinal similarly does not describe all C/LLVM or
machine register assignment. These distinctions preserve actual compiler
knowledge without claiming final backend locations.

The independent reader checks live T/F and G ownership, mode/ordinal/instance
agreement, reference qualifiers, descriptor identity, scalar slot sizes,
explicit pending states and exact complete closure. Both sequences are bounded
at one million snapshots. Reduced models mark the capability unavailable and
omit these properties. The record layout and schema 27 remain unchanged.

## Selected C and LLVM ABI signatures

`selected-backend-abi` is available in full C/Clang/LLVM exports. Native
assembler backends and reduced modes mark it unavailable. The C and LLVM
signature formatters copy the choices they actually made, including nested
function-pointer types. They do not invoke a second formatting or ABI pass.

Global-namespace properties use these decoded values:

| Property | Fields |
| --- | --- |
| `emitted-abi-signature:<id>` | procedure/type symbol, `c` or `llvm`, role, selected result spelling, selected convention spelling |
| `emitted-abi-parameter:<ordinal>` | signature, formal or zero, emitted position, part index, part count, kind, exact type spelling, native dtype or empty, native subtype or empty, attributes |
| `emitted-abi-end:<signature>` | component count, complete selected header spelling |
| `emitted-abi-counts:<module>` | signature count, component count |

Signature and component sequences start at one independently per module.
Positions and part indices start at zero. Roles are `declaration`, `definition`
and `pointer-type`. Explicit identities permit recursive formatting without
retaining native pointers or confusing an inner signature with its caller.
Repeated signatures are separate observations of actual formatting calls.

Kinds are `value`, `argv`, `libc-callback`, `libc-adjusted`, `hidden-result`,
`variadic`, `i386-int128-low`, `i386-int128-high`, `memory-byval` and
`va-list-decay`. A hidden result has no source formal. A variadic marker is
`...`, has zero parts, and describes no fixed value. Ordinary values have one
part. An i386 integer128 formal has two adjacent i64 components in low/high
order. Its LLVM result can instead select void plus an sret pointer with the
actual alignment attribute.

LLVM large System V aggregate arguments retain the selected pointer and byval
attribute; pointer types omit declaration-only parameter attributes. The
selected va_list array decay remains distinct from an ordinary aggregate.
C records also distinguish main argv spelling, callback prototype overrides
and adjusted libc parameter types from the frontend formal type. Native type
fields remain empty when a C-only override does not supply a corresponding
BASIC datatype. They are never inferred from a C spelling.

The selected header is formatting evidence. A C or LLVM type is not final
machine register assignment, a runtime address, or evidence that an external
compiler/linker retained the declaration. Unused source prototypes have no
invented backend signature observation. Function-pointer types remain types.
Source-formal order and emitted order can differ, as for PASCAL; formal IDs
preserve that correspondence.

The reader validates backend/role ownership, exact component positions,
complete split words, formal membership, special attributes, header result
and convention consistency, and complete signature/module closure. Signatures
and components are each bounded at one million. Each spelling is bounded at
65,536 bytes; excessive facts fail publication instead of being truncated.
Module completion or rollback releases all owned signature keys and counters.
The production collector is also exercised independently with the compiler's
real hash, list and allocation modules. These controls reject malformed or
oversized observations, prove nested signatures keep separate identities,
and check that reset, rollback and inactive hooks retain no observations.
The wire record layout and schema 27 are unchanged.

## Selected C and LLVM call-site ABI

`selected-call-abi` covers full C/Clang/LLVM call formatter observations.
Native assembler backends and reduced modes mark it unavailable. The AST
copies its carried caller, expression, statement, source occurrence and
virtual static-target identities immediately before native call dispatch.
Zero means the call carries no such identity. Compiler-generated profiling
and copyback operations receive their own context instead of inheriting the
previous source call. Call target symbols for indirect dispatch describe the
selected procedure-pointer type; the static virtual target has a separate
field.

Global-namespace properties contain these decoded fields:

| Property | Fields |
| --- | --- |
| `emitted-abi-call:<id>` | target/type symbol, stage, direct/indirect dispatch, caller or zero, carried expression or zero, statement or zero, source occurrence or zero, virtual static target or zero, result demanded, result native dtype or empty, result subtype or empty, explicit result spelling, convention spelling, native nesting level, frontend bytes-to-pop counter |
| `emitted-abi-argument:<ordinal>` | call, formal or zero, emitted position, part index, part count, kind, input dtype, input subtype, selected dtype or empty, selected subtype or empty, exact explicit type spelling, attributes, exact selected value spelling |
| `emitted-abi-call-end:<call>` | component count, complete selected call text |
| `emitted-abi-call-counts:<module>` | call count, component count |

The input type is the already lowered operand entering the backend. Its
source spelling and pre-conversion type belong to the source expression and
argument graph. LLVM records its explicit selected result and argument type
tokens. C syntax has no corresponding explicit call result/type tokens, so
those spellings remain empty. Its selected native expression type is copied
where available. A C array callback adapter has no invented BASIC callback
type. Native register-value demand and the frontend bytes-to-pop counter
retain their capture-phase meaning; they describe no final machine location.

Kinds include `value`, `variadic-value`, `hidden-result`, `unmapped-value`,
`i386-int128-low`, `i386-int128-high`, `memory-byval`, `va-list-decay`,
`array-callback`, `libc-adjusted`, `graphics-blender` and
`graphics-blender-context`. A graphics blender retains its selected procedure
pointer type. Its caller-owned generated C context has no invented BASIC type;
both graphics components retain their actual by-value formals and C stage.
Variadic values carry their actual promoted
types and share the declaration's variadic marker symbol. Hidden result
storage has no source formal. An argument emitted without a formal or carried
hidden-result context remains `unmapped-value`. Split values keep adjacent
low/high parts and the same input type. Memory-byval and sret attributes are
copied from the actual call formatting branch. Component positions describe
emitted order, including PASCAL's reversed formal order.

LLVM's selected builtin route can consume a call without entering the ordinary
call formatter. The full LLVM-only `llvm-builtin-call-lowering` capability
exposes separate `emitted-abi-builtin:<ordinal>` properties containing target,
`llvm-builtin-lowering`, caller, carried expression, statement, source
occurrence, virtual static target and nesting level. The target here is a
direct builtin and the virtual target is zero. `emitted-abi-builtin-count:<module>`
closes that sequence. These receipts identify selected builtin lowering;
they do not invent an ordinary call or assert that one machine call results.

The reader checks ownership, context references, fixed versus variadic formal
membership, native types, complete split pairs, component spellings against
selected call text, and exact call/module closure. Call, component and builtin
sequences are independently bounded at one million; individual text fields
are bounded at 65,536 bytes. Completion and rollback clear all copied state.
The producer retains no AST, symbol, expression-tree or virtual-register
pointers. The record layout and schema 27 are unchanged.

## Native object tables and RTTI phases

Full models advertise `native-object-model` for every backend. Reduced modes
mark it unavailable. The compiler copies its completed initializer payloads
and assigned virtual-member indices; the observer performs no lookup,
override selection, formatting or object-model lowering.

Every type/union `U` has an `object-model-snapshot:<ordinal>` property on that
type. Its fields are state, declared base type or zero, table symbol or zero,
RTTI symbol or zero, table element count, abstract count, table-unused flag,
RTTI-unused flag and has-RTTI flag. States are `plain`, `pending`, `owned`,
`runtime` and `runtime-pending`. A plain type retains zero virtual storage.
A pending snapshot keeps its actual incomplete pointers. The compiler's
OBJECT root has an external RTTI declaration and no compiler-owned table
symbol; runtime snapshots preserve that boundary.

Other properties belong to the module's global namespace:

| Property | Decoded fields |
| --- | --- |
| `virtual-table-build:<id>` | owner type, table, RTTI, declared base type, base table or zero, table elements, selected base elements, actually copied elements, unused-table flag |
| `virtual-table-slot:<build>:<index>` | `null` or `address`, selected symbol or zero, actual byte offset, actual assignment bytes |
| `virtual-table-member:<build>:<ordinal>` | assigned slot, declared procedure, abstract flag, overridden procedure or zero |
| `virtual-table-end:<build>` | actual slot count, own assigned-member count |
| `rtti-initialization:<ordinal>` | owner type, RTTI symbol, state, declared base type or zero, selected base RTTI or zero, selected name literal or zero, stdlib-table state, field count, three actual field offsets |
| `object-model-counts:<module>` | type snapshots, table builds, slots, assigned members, RTTI events |

Slots start at zero. Slot zero is the reserved null pointer; slot one points
to this table's RTTI. Method slots start at two. The runtime virtual pointer
uses the method portion of this native layout. Selected method addresses
describe the table for that known class; they do not identify a dynamically
dispatched object's actual class.

The base's copied payload and the type's own declarations remain separate.
Concrete members replace their assigned slot. A new abstract slot keeps its
native null initializer. An abstract redeclaration of an inherited concrete
method can retain the inherited pointer because the compiler does not replace
that entry. The reader preserves that actual result instead of changing it
to null from the declaration's abstract flag.

With `-z optabstract`, an unused pure-abstract type can have a deferred RTTI
placeholder. Its receipt contains state `deferred`, unavailable stdlib state,
zero selected name/base payloads and no field offsets. A later descendant can
activate the descriptor, producing a separate `activated` receipt with the
actual three pointer fields. Normal creation uses `initialized`. Literal
symbols supply exact mangled RTTI identity bytes, including namespace identity.
An optimization-skipped base payload records zero selected/copied elements
while the declared base and its independent table remain identifiable.

The reader requires complete native slot/member sets, checks copied contents,
overrides, field offsets, RTTI state transitions and per-type/module closure,
and exposes each slot's declaration, selected member and copied-from table.
Removing facts and correcting totals cannot hide a missing type snapshot,
assigned abstract member, owned table build or required RTTI activation.
Counts and traversals are bounded at one million, and pointer-conversion
inspection is bounded. The observer owns counters and copied data only;
completion and rollback retain no AST or symbol pointers. Schema 27 and the
wire record layouts are unchanged.

## Startup registrations and guarded instance paths

Full models advertise `native-startup-lifecycle`. Reduced modes mark it
unavailable. The observer copies native list append order, accepted source
priorities, generated wrapper ownership and actual backend registration
choices. Registration order and emission order remain independent sequences.
They establish no extra ordering guarantee for the target loader.

All properties belong to the module's global namespace:

| Property | Decoded fields |
| --- | --- |
| `startup-registration:<ordinal>` | procedure, constructor/destructor kind, append ordinal within that native kind's list |
| `startup-priority-input:<ordinal>` | procedure, accepted source priority |
| `global-instance:<id>` | variable, initializer-present flag, cleanup-requested flag |
| `static-instance:<id>` | variable, parent procedure, cleanup wrapper or zero, initializer-present flag, cleanup-requested flag, atexit-expression-created flag, path purpose |
| `static-instance-guard:<ordinal>` | static path, flag variable, exit label, `zero`, `before-actions` |
| `startup-instance-wrapper:<ordinal>` | generated procedure, constructor/destructor kind |
| `global-instance-action:<ordinal>` | global instance, wrapper procedure, initialize/cleanup kind, ordinal within that wrapper's traversal |
| `static-cleanup-body:<ordinal>` | variable, parent procedure, cleanup wrapper |
| `startup-emission:<ordinal>` | procedure, kind, backend stage, role, requested native priority, selected/encoded priority or empty, placement, exact selected fragment/name |
| `startup-lifecycle-counts:<module>` | nine counts in the table's family order, excluding this closure |

MinGW C startup groups use the `wrapper-call` role. The procedure still names
the original BASIC callback; placement names `fb_c_startup_c_<priority>` or
`fb_c_startup_d_<priority>`, and the selected fragment is its emitted C callee
followed by `()`. Default priority is 65535 for grouping, while requested and
selected priority fields retain the native default/explicit distinction. The
reader requires the selected callback name, kind and priority to agree. These
C wrappers do not create BASIC procedure identities or reorder source lists.

The source parser assigns priority after appending a constructor/destructor
to its native list. Separate receipts preserve that sequence instead of
publishing an earlier zero as the final priority. Generated wrappers can have
the native default priority without a written priority input. Existing
procedure/variable/label declaration-statement properties retain the native
statement counter; those values do not come from semantic export-ID order.
Procedure status flags remain distinct from symbol status flags.
The native `gosub-label` flag denotes the assembler landing pad: C/LLVM and
`-z gosub-setjmp` keep it false even for a source GOSUB target. Source `SOP`
receipts retain the GOSUB operation independently of that backend flag.

The full-only `accepted-declarator-order` capability supplies a separate
`accepted-declarator-order:<ordinal>` sequence for the accepted DIM, STATIC,
COMMON, EXTERN, CONST and VAR group inputs. Its fields are declared symbol,
group owner, declaration group identity, item ordinal, accepted statement and
source occurrence. `accepted-declarator-count:<module>` closes the sequence.
This is the order of actual accepted parser inputs. In unscoped dialects,
native declaration statement numbers can be equal because storage declarations
move to function scope; the source sequence preserves their distinct order.
The reader requires one matching native group input per receipt and rejects
removed receipts even when the advertised count and ordinals are corrected.

Full models advertise `native-block-structure`; reduced modes omit these
observations. Namespace-owned K records retain the native AST wrapper data
before procedure loading and scope break-list consumption:

| Property | Value fields |
| --- | --- |
| `native-procedure-block:<ordinal>` | procedure, entry label, exit label, first native statement, last native statement, native ismain flag |
| `native-scope-block:<ordinal>` | scope, parent procedure/scope, procedure, first native statement, last native statement |
| `native-scope-exit:<ordinal>` | procedure, origin procedure/scope, target label, native depth, native statement, native line, accepted statement or zero |
| `native-exit-cleanup:<ordinal>` | source exit ordinal, ordinal within that exit, storage symbol, owning procedure/scope |
| `native-scope-exit-end:<exit ordinal>` | actual selected cleanup count |
| `native-block-counts:<module>` | procedure, scope, exit and cleanup observation counts |

The additional `native-block-provenance` capability supplies
`native-block-origin:<ordinal>` with block kind (`procedure` or `scope`),
block symbol, creation statement, source occurrence and configuration. The
last three fields are the AST constructor's copied context; zero preserves an
absent origin for generated nodes. An origin does not classify a generated
block as authored source. Repeated includes retain different source occurrence
identities even when their paths and source text are equal.

Each selected cleanup also has `native-cleanup-insertion:<cleanup ordinal>`
with a zero/one flag copied from the result of `astAddAfter`. The compiler's
`astUpdate` can replace or eliminate the destruction expression, so capture
tags the actual returned root. Retained nodes have a `native-exit-cleanup`
property pointing to that selected cleanup. The reader requires one retained
root per inserted action, none for an eliminated action, and the same exiting
procedure. `native-block-provenance-counts:<module>` closes block origins and
retained cleanup-node links. Removing a link and correcting the advertised
link count still contradicts the independent insertion choice.

Surviving BRANCH nodes carry `native-scope-exit` with their original exit
ordinal. A source exit can survive as history after native optimization removes
its branch. Its receipt does not claim the transfer executes. Cleanup records
are captured only after the compiler actually creates a destruction expression;
they describe insertion order for that particular exiting edge. No list or
cursor addresses are exported. Native statement intervals are compiler counters,
not source ranges or accepted declaration ordinals. The native ismain input is
kept independently of the invocation's module/link role.

These records cover native scope-break processing, including routine returns,
GOTO and structured EXIT/CONTINUE paths. GOSUB calls/returns have their separate
statement operations and native transfer records; they do not acquire invented
scope-exit cleanup. Conditional temporary lifetime, late error-handler transfers
and a complete final execution graph require their respective capabilities.

Full models advertise `native-lexical-cleanup` for normal scope/procedure
teardown. These observations describe the existing reverse symbol-table
traversal, including groups that select no destructors:

| Property | Value fields |
| --- | --- |
| `native-lexical-cleanup-group:<ordinal>` | owning scope/procedure, procedure, current statement or zero, source occurrence or zero, configuration or zero |
| `native-lexical-cleanup:<ordinal>` | group, ordinal within that traversal, selected storage, zero/one inserted-root flag |
| `native-lexical-cleanup-end:<group>` | selected action count |
| `native-lexical-cleanup-counts:<module>` | group, action and retained-node-link counts |

An inserted root has a node property `native-lexical-cleanup` naming the
selected action. Capture occurs after `astAdd` returns from native AST updating.
The reader closes every native block owner, including empty groups, requires
actual automatic-cleanup storage owned by that block, and checks retained roots
against insertion choices and procedure phases. Source-exit cleanup has its
separate exit identity; a node cannot acquire both owners. Native selection
excludes borrowed, static and plain storage. A retained teardown action is part
of the observed procedure body and does not establish that a runtime path
reaches it. Conditional temporary lifetime and late lowering still require
their separate observations.

The full-only `native-temporary-lifetime-events` capability preserves native
destructor-list transitions in `native-temp-event:<ordinal>` K records. The
first value field is the event kind; the remaining fields are:

| Kind | Value fields after kind |
| --- | --- |
| `add` | native generation, storage symbol, cookie, reference count, scope occurrence or zero, reset epoch, statement or zero, source occurrence or zero, configuration or zero, current procedure or zero |
| `reference-add`, `reference-remove` | generation, current cookie, new reference count |
| `rescope` | generation, old cookie, new cookie |
| `remove` | generation, reason (`flush`, `discard`, `reference-release`, `explicit-delete`) |
| `scope-begin` | reset epoch, native cookie, allocated flag, new depth |
| `scope-end` | scope-begin event identity, native cookie, new depth |
| `flush-begin` | reset epoch, selected native cookie |
| `flush-action` | flush-begin event identity, selected generation, destructor-expression-created flag |
| `flush-end` | flush-begin event identity, selected-action count, removed-entry count |
| `conditional` | result storage, actual true-branch flush or zero, actual false-branch flush or zero |

`native-temp-counts:<module>` closes event, registration, flush, conditional,
live-entry and open-scope counts. Native generation distinguishes registrations
before list storage is recycled. Scope occurrences use their begin event IDs;
cookie integers alone are insufficient because flush(0) resets their allocator.
Reset epochs record that reset without claiming that a numeric cookie is a
globally unique region identity. A scope can be reopened with an existing
cookie. Flush observations name the registrations actually selected by the
native traversal, including cancellation tombstones, without inferring a new
selection from the cookie history.

IIf lowering supplies the identities returned by its actual two branch flush
calls. Retaining actions for both branches does not mean both execute. Constant
folding can instead unscope the selected arm and mark the other for discard;
discarded entries do not acquire destructor actions. The reader replays native
reference/cookie/removal state, nested scope and flush occurrences, and their
closures. A created destructor expression is an observation before later AST
updating; it is not a claim about final machine actions or reachability.

The additional full-only `native-temporary-cleanup-nodes` capability attaches
`native-temp-cleanup` to retained N records, naming their original flush-action
event. `native-temp-action-nodes:<event>` records the actual projection count
for every selected action, including zero. Cloned roots can retain the same
action provenance. `native-temp-projection-counts:<module>` closes action
projections and retained node links. Zero means no tagged root was retained in
the exported AST; it does not invent an optimization reason or runtime outcome.

The reader checks each projected action was actually created, remains in the
same module, and agrees with its per-action and total counts. For IIf branch
actions it also follows the retained EV true/false arm trees and rejects a
cleanup node assigned to the opposite branch, even if both flush IDs exist.

Full models advertise `native-ast-load-actions`. Namespace-owned K records
preserve native recursive loading intervals and actions after the retained
pre-load AST snapshot:

| Property | Value fields |
| --- | --- |
| `native-load-enter:<ordinal>` | parent load or zero, procedure, own snapshot origin or zero, inherited snapshot origin or zero, actual native AST class, construction statement or zero, source occurrence or zero, configuration or zero, native emission flag, depth |
| `native-load-end:<load>` | zero/one produced-IR-value flag |
| `native-load-call:<ordinal>` | active load, selected callee declaration, indirect flag, `call` or `profile-end`, native runtime-declaration flag |
| `native-load-check:<ordinal>` | active load, `bounds-or-dimensions` or `null-pointer`, actual continuation label, `nonzero-handler`, `unknown-indirect` |
| `native-load-counts:<module>` | load-entry, load-return, emitted-call and check-transfer counts |

Own snapshot origin is copied through cloning as provenance. It does not claim
the clone is the original N occurrence. A newly created loader node can have no
own origin and inherit the enclosing load's origin. Entries record the actual
node class at loading; it can differ from an earlier snapshot after native
updating. No IR value, register or callback address is serialized.

Intervals are ordered compiler loading work. Both IIf arms can be loaded while
emitting guarded runtime paths; this sequence does not claim both arms execute.
Likewise, the native emission flag distinguishes an unemitted private body.
Its unused loader return carrier is not inspected or reported as an IR value.
Calls are observed at actual IR dispatch, including runtime Unicode scalar reads
created inside the USTRING index loader and direct profiling completion calls.
Bounds/null checks retain the actual continuation and the native conditional
handler transfer, whose dynamic target remains unknown. The reader requires
properly nested intervals, active action owners, class/policy consistency,
same-module snapshot/source references and complete closure. These records do
not advertise a complete final machine graph or external-call effect summary.

`native-ast-load-payloads` adds a shape and active payload for every load entry.
`native-load-shape:<load>` contains raw datatype in the selected native/stable
encoding, subtype, attached symbol, vector width and left/right child presence.
`native-load-payload:<load>` starts with an active-union kind and its fields:

| Kind | Fields after kind |
| --- | --- |
| `none` | empty field |
| `constant` | exact value kind, exact value text or empty unavailable value, written-suffix flag |
| `result-load`, `assignment`, `address-of`, `label`, `conditional` | result flag, assignment options, initialized address opcode, label flush flag, or false-target symbol respectively |
| `operator` | native opcode, mapped code, option bits, optional extra target |
| `call` | declared argument count, runtime flag, optional result temporary, optional static virtual target, pointer-expression flag |
| `conversion` | performs conversion, float narrowing, dropped const |
| `offset`, `index` | signed offset; index additionally has native multiplier |
| `sequence` | `left`, `right` or `none` result edge |
| `memory` | opcode, mapped code, byte count, fill byte |
| `stack`, `runtime-macro` | opcode, mapped code |
| `loop` | opcode, actual loop target |
| `jump-table` | pair count, unsigned bias/span, default target |
| `assembly` | entry token count, unknown-memory/register/control contract |
| `text`, `debug` | literal text; debug has opcode, scalar extra and filename |

The `text` payload has one free-form field after its kind. Tabs in literal or
debug-source text remain part of that field; the reader splits only the first
separator. Structured union payloads retain their exact field counts and kind
checks. This does not change the outer record escaping or transport schema.

`native-load-argument:<load>:<zero-based ordinal>` retains parameter, passing
mode, byte count, raw datatype, subtype, operand snapshot origin and omission
flag. `native-load-jump:<load>:<ordinal>` retains unsigned value/target pairs.
`native-load-assembly:<load>:<ordinal>` retains text-or-symbol tokens at entry.
`native-load-payload-counts:<module>` closes shapes, payloads, arguments, jump
pairs and entry assembly tokens. The reader enforces active-class contracts
and compares call/table/token sequences with their independent native counts.
ADDROF exposes only its initialized opcode, never stale operator union slots.

The separate `native-asm-load-emission` capability observes the actual token
stream after native line joining. `native-load-assembly-output:<ordinal>`
contains active load and token count;
`native-load-assembly-output-token:<ordinal>:<token ordinal>` contains kind,
symbol or zero, and text. `native-load-assembly-output-counts:<module>` closes
groups and tokens. C/LLVM can transfer later ASM line streams into the current
statement after entry; the later emptied nodes do not acquire another emission.
Entry payload and emitted stream therefore remain distinct, both observable.

Global instance IDs follow actual native list insertion. Generated initialization
actions follow the native forward traversal; cleanup follows the reverse
traversal, filtered by the actual initializer/cleanup flags. Each action names
its real generated wrapper. The existing procedure graph retains the body.
These are compiler-generated actions, not additional source callee references.

Local static records describe guarded paths. Their purposes are `initialization`
and `array-allocation`; the same storage can have distinct paths. The actual
native flag branch skips the path when nonzero, sets it before the actions,
and keeps temporary destruction inside that path. A created atexit expression
is a conditional registration site, not proof that execution reached it.
Only emitted parents receive generated static cleanup body receipts; an
unused parent's declared static does not invent a flushed cleanup body.
The observer adds no runtime synchronization or initialization guarantee.

C records exact constructor/destructor attributes, keeping declaration and
definition roles separate. An implicit C priority has an empty encoded field.
LLVM array entries retain the selected number, including its actual default
conversion from zero to 65535. GAS records the logical section request and
native priority argument. GAS64 records the selected section, including shared
library arrays and NetBSD's reversed finalizer suffix. These fields describe
their specific backend phase rather than one invented universal runtime order.

The reader checks symbol classes, append/action ordinals, forward/reverse
instance order, wrapper ownership, guarded atexit paths, emitted-parent cleanup
coverage, target-stage choices and complete module closure. Each sequence is
bounded at one million and emitted fragments at 65,536 bytes. Completion and
rollback reset copied counters; no native list or tree address is serialized.
The new field in the private global-instance list stores only the copied
module-local identity. Schema 27 and the wire record layouts are unchanged.

## Source statements and compounds

`ST` opens a parser dispatch observation and `STE` closes it at the last
consumed token. The parser route distinguishes declarations, compounds,
calls/assignments, intrinsic statements, assembly, pointer operations, labels,
aggregate members, enum lines, and assembly lines. Outcomes are `parsed`,
`recovered`, or `unmatched`; the last two must retain their provisional meaning.
Comments and line separators do not become accepted statements. Empty colon
separators can produce an unmatched dispatch with no valid combined range.

Parent statement identities describe nested grammar calls, including inline
IF bodies and aggregate members. `BLK`/`BEND` describe the active compound
stack, whose lifetime can span many statements. Kinds are `if`, `for`, `do`,
`while`, `select`, `with`, `scope`, `namespace`, `extern`, `procedure`, `type`,
`union`, `enum`, and `assembly`. One NEXT statement can close several FOR
compounds. An aggregate or single-line compound can close inside its opening
statement. This containment graph does not supply execution or branch selection.

Opening and closing locations preserve logical coordinates. `LOC statement`
and `LOC construct`, with role `range`, independently retain the original
physical span when both endpoints belong to the same source occurrence.
Continuations and colon-separated statements keep their actual boundaries.
Remapped locations retain their conservative editing policy. Macro replacement
statements retain macro origins without invented physical spans. Inactive
preprocessor bodies do not acquire statement or compound observations.

`OWN` attaches bindings, declaration occurrences, expressions, and AST nodes to
their observed statement. An AST node keeps the statement that created it;
cloning preserves that identity even when emission happens later. Generated
cleanup and other compiler nodes can therefore have a statement owner while
retaining no editable node range. Ownership alone does not prove a written
operation, runtime execution, or an original source token for a generated node.

Completed output closes all statement and compound stacks. Expression recovery
can retain unfinished observations with its RECOVERY footer. The reader checks
nesting, closure, source/configuration identities, and same-module fact
ownership independently of transport totals.

## Source analysis relationships in schema 25

`H node <id> expression <id> source-expression 0` connects a surviving AST
allocation to the typed source observations actually attached to it. Multiple
precedence results can share an allocation, and cloned initializer nodes can
share their source observations. The exporter retains an immutable association
chain until the module closes. It does not infer this link from overlapping
source ranges or recycled pool addresses.

These links describe the exported compiler phase. A typed call may disappear
when a constant short-circuit condition is lowered. Absence of a link means
that no associated node was exported; it does not by itself prove execution,
purity, reachability, or a particular reason for removal. The expression-link
capability is therefore `partial`.

`H node <id> binding <ordinal> source-binding 0` identifies an actual written
variable/member occurrence retained by that node. The ordinal counts B records
from one across the invocation. `ACC` gives its parser-selected use role:
`read`, `write`, `read-write`, `address`, `byref`, or `callee`. A field write
does not classify its containing pointer or index as written. Passing BYREF
does not assert that an unknown callee mutates the object. Uncovered binding
routes have no ACC and must retain an unknown use role. ACC remains available
in bindings-only exports.

Argument nodes now have the boolean `default-argument` property. It captures
whether the actual argument was absent before optional initializer cloning.
This is independent of `passing-mode=default`, which means the formal selects
the passing convention. An explicit value equal to the default therefore
remains distinguishable from an omitted argument.

SOP records identify `file-open`, `file-close`, `file-seek`, `file-get`,
`file-put`, `file-lock`, `file-unlock`, `file-rename`, and `line-input` after
their actual grammar route succeeds. Their ST/STE owner supplies the statement
extent, configuration, module, and source context; OWN links connect generated
operations with that owner. Identifier lookalikes and graphics GET/PUT routes
do not acquire a file-operation classification. These observations describe
accepted source operations, not runtime success or external effects.

Rejected parser roots can retain an unformattable datatype or a missing nominal
subtype. `native-expression-recovery` then records the common root snapshot with
kind `unformattable-type` and the actual exporter guard site. Such a root does
not become an E record and does not enter the ordinary diagnostic type formatter.
This preserves native diagnostics and avoids inventing a normalized type from
recovery bits. Other observations in the rejected statement remain provisional.

Native overload and access explanations

Full and expression models advertise `native-overload-explanations` as available.
Bindings models advertise it as unavailable. This capability covers the native
`symbFindClosestOvlProc` and nonempty `symbFindCastOvlProc` searches, plus actual
`symbCheckAccess` and `symbCheckAccessStruct` returns. It does not claim a complete
lexical or prototype lookup trace.

Module metadata `native-resolution:<ordinal>` forms a dense native event stream.
The value's first tab-separated field identifies the event. Scope and candidate
IDs are local to this module and this attempt. Names and owner names are copied
hints rather than invented S identities; candidates are not call, binding or
effect records. No pointer is retained or used later to reconstruct a decision.
The source point is the lexer's last consumed token at observation time. A zero
ST means no current parser statement; that point is not a certified callee extent.

```
begin     scope parent-scope parent-candidate kind args options requested-type ST CFG SRC point[7] symbol[8]
candidate scope candidate ordinal pass symbol[8]
argument  scope candidate ordinal score reason argument-mode parameter-mode optional dimensions parameter-type parameter-subtype argument-present argument-class argument-type argument-subtype parameter-name
score     scope candidate score matches exact-count-known exact-count effective-parameters reason native-error-code
rank      scope candidate action maximum-score tied-best-count current-choice
end       scope choice confirmation maximum-score tied-best-count native-error-code returned-procedure
access    scope candidate route allowed ST CFG point[7] symbol[8]
```

A symbol snapshot has presence, raw native class, datatype, attributes, procedure
attributes, declared parameter count, inner-escaped name and inner-escaped owner
name. Only procedure symbols have a nonnegative parameter count. An absent
snapshot uses class zero, the invalid datatype sentinel, zero attributes,
parameter count -1 and empty names. A point has inner-escaped filename, source
context, displayed line/column, raw line/column and physical flag. Nonphysical
points keep raw coordinates zero. Datatype bits follow the selected type ABI.
The flag describes the lexer's raw origin, not edit eligibility. A direct token
under `#line` can retain its physical root SRC and raw line while displaying a
logical filename/line. Such a point does not certify a B/E/ST edit range.

Kinds are `closest`, `cast` and `cast-precision`. Passes are `screen`, `confirm`,
`cast` and `precision`. The native closest resolver screens the real chain and
then confirms its proposed winner. Both passes are preserved, including nested
constructor and CAST searches; the observer does not rerun either pass. Candidate
order is observation order, including those nested searches. Exact counts that
the native argument-count gate did not initialize have known=false and value -1.
Property getter/setter filtering is recorded separately from parameter mismatch.

Argument reasons distinguish omitted optional/required values, descriptor
mode/type/rank checks, BYREF rules, constant compatibility, constructor/CAST
conversion, enum mismatch and ordinary type differences. Trailing optional or
required parameters were inspected without a native argument score: their score
is -1, argument mode -1 and argument root absent. Their ordinals are the native
loop positions. After an earlier mismatch the native trailing loop can inspect
the still-current formal; the snapshot preserves that actual formal. Precision
CAST selection also has score -1, with an observed better/skip branch instead of
a fabricated conversion score. Ranking distinguishes better, tied, inferior,
rejected and binary-operator-ineligible candidates. Access checks retain the
actual allowed result and `member` or `type-chain` route, including checks made
after an overload resolver returned. A local returned procedure does not prove
that later access/argument checks passed or that the call executes.

Every available module has `native-resolution-policy`: native minor scale,
type-match score, full-match score, maximum nesting depth and event limit. These
ranking constants remain native under stable-v1 datatype encoding; expression
models need them even though they omit the primitive Y table. Mandatory
`native-resolution-counts` has event, scope-open, scope-close, candidate, score,
argument, rank and access counts, followed by remaining scope depth. Accepted
modules must close every scope and candidate. Rejected modules can retain an
explicit unfinished stack. Reset and discarded parser attempts restart IDs.
Publication fails rather than dropping events at the 1,024-depth or 1,000,000-event
bounds. Lexer probes, PP expression evaluation and disabled exports add no facts.

The CAST conversion-score remap now subtracts HALFMATCH from that score band
before adding CONVMATCH. The previous TYPEMATCH subtraction turned a valid exact
half-match conversion into NO_MATCH. Boundary checks and actual overloaded calls
with export off/full/expression/bindings verify the corrected choice and one-time
conversion evaluation. Variadic or AS ANY overload declarations that the native
compiler rejects do not acquire considered candidates; ordinary variadic calls
retain their existing call-argument semantics without invented overload scoring.

Native resolution identity contexts

`native-resolution-contexts` is available in full and expression models and
unavailable in bindings models. Each `begin`, `candidate`, `argument`, `end` and
`access` event has one `native-resolution-context:<event-ordinal>` module value:

```
subject-SID left-type-SID right-type-SID argument-E-ID left-type[8] right-type[8]
```

The two type payloads use the same copied symbol-snapshot layout as native
resolution events. For `begin`, left describes the head procedure's return
subtype and right describes the requested CAST subtype. For `candidate`, left
is that procedure's return subtype. For `argument`, subject is the actual formal,
left is its nominal subtype and right is the argument's actual subtype. For
`access`, subject is the checked symbol and left its subtype. For `end`, subject
is the actual returned procedure and left its return subtype; failed searches
have no returned subject. Other right-type positions are explicitly absent.

Full models use the existing S identity registry, including its nominal and
lexical parent closure. Same-spelled nominal types and overloads therefore stay
distinct without joining by hints. Expression models retain copied type payloads
with all three unavailable S references zero. Argument E references copy an
existing parser association; no new E record is forced for a synthesized,
omitted or already-erased operand. No native pointer survives the callback.

The overloaded call parser also emits `native-resolution-use:<scope-ID>` after
its actual closest-procedure search. Its twelve fields are site presence,
inner-escaped filename, SRC, displayed start line/column and end line/column,
raw-origin-valid flag, and raw start line/column and end line/column. A missing
site has no invented coordinates. A present site is a copied parser input,
separate from edit eligibility. Rejected searches retain their source attempt.

If the parser actually exports a callee B record, full models additionally have
`native-resolution-bound-use:<scope-ID>` whose value is that existing B ordinal.
It must name the procedure returned by the native search. This does not declare
that later argument construction succeeded or the call executes. Expression
models publish no unavailable callee bindings. A generated callee uses
`native-resolution-macro-use:<scope-ID>` instead: its positive value is the
existing macro reference ordinal, tied to the returned procedure's macro origin.
It is never reinterpreted as a B ordinal or an editable location. The existing
source-call macro node/count contract remains unchanged. Mandatory
`native-resolution-context-counts` closes context, parser-use and total bound-use
(B or macro reference) counts,
including zero. Direct non-overloaded calls and resolver routes outside this
parser entry point do not acquire fabricated overload-use receipts.

Native intrinsic dispatch observations

The `native-intrinsic-dispatch` capability is available in every model mode.
Module metadata `native-intrinsic-dispatch:<ordinal>` records the actual switch
arm entered by `cQuirkStmt`, `cQuirkFunction`, and their sound/graphics dispatchers.
Ordinals count completed callbacks, so nested functions finish before an
outer intrinsic or PRINT statement. The mandatory `native-intrinsic-dispatch-count`
includes zero and resets with each module and discarded parser attempt.

The metadata value contains 26 tab-separated fields:

```
kind route token accepted errors-before errors-after outcome ST CFG
root-present raw-AST-class datatype
entry-point[7] last-consumed-token-point[7]
```

`kind` is `statement` or `function`; `route` names the native grammar routine
selected by that switch arm. `token` is the raw native token ID, including the
ASCII question mark used for PRINT. Each point contains inner-escaped filename,
source context, displayed line/column, physical line/column and physical flag.
These are observed points rather than a certified expression extent. The entry
point is copied from the already-fetched lexer token without another token query
or identifier-hint capture. Generated and remapped points retain their native
physical policy.

`accepted` copies the native nonzero statement return or nonnull function root.
`outcome` is `recovered` when the native error counter increased, otherwise
`accepted` or `declined` according to that return. LINE, VIEW, GET and PUT can
first decline a nongraphics grammar and then select their graphics grammar.
Those are separate observations. A later enclosing expression or statement can
still fail after an intrinsic locally returned without errors. Neither local
acceptance nor a returned root proves runtime success or execution.

Function snapshots copy only the common AST class and unsigned datatype bits;
the datatype follows the selected native/stable-v1 ABI. Statement observations
have no retained root. An absent root uses class zero and the invalid datatype
sentinel. There is no retained AST pointer, invented E/N identity, implicit
source binding, or effect inference. Folded intrinsic results therefore remain
observable even when no runtime call survives. Preprocessor evaluation, lexer
probes, inactive code, unselected fallthrough and ordinary identifier lookalikes
produce no dispatch facts. The module fails publication when another observation would exceed 100,000
rather than silently truncating coverage.

This capability covers the named dispatchers. Source operations handled by
other grammar entry points still require their own records; this is not a claim
that the entire G12 source-operation inventory is complete.

Full and expression-only models advertise `source-va-list-operations` as
available. Bindings-only models advertise it as unavailable. After the parser
accepts a C vararg macro, an `EX` record with family `runtime-macro` records one
of four operator codes:

- `va-start` and `va-copy` require left and right expression operands.
- `va-arg` and `va-end` require a left operand and a zero right operand.

The result E record has the same operator code and the `builtin` operator kind.
An operation's list operands use either the normalized `va_list` modifier or,
on pointer-based ABIs such as Win32 GAS, the parser's compatible `Any Ptr`
representation. A primitive non-pointer is not a valid list operand.
`Cva_Arg` remains a typed value expression. The GCC backend represents
statement-only `Cva_Start`, `Cva_Copy`, and `Cva_End` nodes with AST class 44,
raw operator -1, invalid data type 2147483648, and an empty source type spelling.
Raw datatype fields use unsigned 32-bit decimal values on every compiler host.
The producer converts through an unsigned 32-bit value before widening for
formatting, so 32-bit hosts preserve the invalid-type sentinel as 2147483648.
A reader may accept that empty spelling only when the same module advertises
the capability and a matching, well-formed runtime-macro EX record exists.
Other missing expression type spellings remain malformed. Backends that retain
a typed surrogate result continue to use the ordinary typed E contract.

These records describe accepted source operations and their direct operands.
They do not infer the effects of external consumers, indirect storage, fields,
arrays, aliases, or parameter passing. The observer borrows the lowering inputs
and does not alter generated code.

The parser also supplies `goto`, `gosub`, `gosub-return`,
`gosub-return-label`, `procedure-return`, `on-goto`, `on-gosub`,
`on-error-set`, and `on-error-clear`. The `statement-control-operations`
capability describes this vocabulary in full, bindings and expression modes.
The actual dispatch determines the observation: RETURN follows its selected
language options, while the ON parser distinguishes error-handler changes and
computed GOTO/GOSUB. Bound label references retain the same ST owner and target
identity. Macro expansions retain their accepted operations even when no
physical reporting range exists. This classification does not itself prove
reachability, runtime return success or resource cleanup.

CAP records describe availability per module and export mode. `available`
means the named observation family is supplied under the documented contract;
`partial` means consumers must account for uncovered routes or phases;
`unavailable` means this artifact does not supply that analysis. In particular,
external-call effects and alias analysis remain unavailable. END only confirms
artifact completion and totals, and must not be used as a semantic capability
claim. Full AST/default-origin facts are unavailable in bindings/expression
modes, while source constructs and selected statement operations remain.

The Python reader and the editor decoder reject dangling expression/binding
links, invalid access roles, malformed capability values, and invalid statement
operation owners. The corpus reductions distinguish source typing from retained
calls and verify source access roles without enabling debug information.

## Committed OPTION occurrences and opening tokens

The full model advertises optional `option-base-occurrences` and
`statement-opening-tokens` capabilities. Bindings/expression-only modes mark
these unavailable. Existing schema-27 clients may ignore the new OPT keys,
CAP names and LOC role; the schema and AST-code version remain unchanged.

Each parsed OPTION route adds `OPT <committed CTX> language-default
option-statement-<ST id> <kind>`. Kind 1 means the BASE route; kind 0 means
another OPTION route. BASE adds `base-statement-<ST id>` with the actual
parser-consumed scalar. Its ordinary context `base` agrees. ST's own CTX is
the entry configuration, before the declaration changes its default. The
occurrence keys remain unique even when repeated directives change nothing.
Recovered statements are not accepted declarations and must retain their
STE outcome and unsuccessful artifact status.

These facts observe the existing numeric-token `CLng` text conversion. They
do not create expression nodes for OPTION operands or alter accepted syntax,
default bounds, diagnostics or generated code.

`LOC statement <ST id> opening-token ...` describes the independently saved
lexer opening token when it has a raw source location. It is serialized
after STE for existing streaming readers. A macro operand can invalidate the
whole range without invalidating the physical opening token. A generated
keyword has no invented token location: MR/MI ancestry retains its actual
physical invocation instead. Logical #Line remapping uses the existing
FILE/SRC physical-coordinate mapping. These token extents are not substitute
whole-statement ranges and do not claim source coverage for generated tokens.

`option-defaults.bas/.bi` exercise includes, option routes, repeats, macros,
conditionals, logical remaps and actual array lower bounds. The focused tests
also cover operand-macro tokens in both byte orders of UTF-16/UTF-32 and
byte-identical ordinary emission across the selected compiler backends.

## Original formal passing modes

Full schema-27 models advertise `formal-passing-modes`. The parameter parser
records `K symbol <original-id> formal-accepted-mode <1..4>`,
`formal-written-mode <0..2>`, `formal-declaration <DCL-id|0>` and
`formal-role <prototype|definition>`. Accepted values are FB_PARAMMODE:
BYVAL, BYREF, BYDESC and VARARG. Written zero means no mode word was consumed;
one/two mean an actual BYVAL/BYREF token, including macro expansion.

The original parameter exists before prototype merging or callback interning.
Its K receipts must not be moved to a canonical G replacement. Existing
formal-span-kind marks independent written membership; hidden receivers have
no such grammar. An unlocated generated name can have DCL zero and retain
`MR symbol <id> <expansion> formal-name` without a fabricated source range.
Physical names retain their original declaration LOC even when another part
of the formal is generated. Compact modes mark the capability unavailable
and omit these receipts. No grammar, defaults, warnings or generated code
are changed by these optional observations.

## Direct source writes and FOR counter initialization

Full schema-27 models advertise optional `for-counter-writes` and
`direct-source-writes` capabilities. Compact models mark them unavailable.
FOR's existing-variable counter occurrence now retains the initialization
write that this parser previously lowered directly without an access hook.
Bounds, steps and actual body uses keep their independent read observations.
The generated loop does not read the counter's incoming value. The existing
rejection of a BYREF/dereference counter remains unchanged.

`K symbol <variable-id> direct-source-write <0|1>` is a refreshable presence
flag, not an occurrence count or an edit location. Explicit zero is exported
for unmodified variables and live parameter slots. One records a parser-owned
direct destination: ordinary/compound assignment, FOR initialization, SWAP,
READ, INPUT, LINE INPUT, GET destination/byte-count outputs, MID or LSET/RSET.
Capturing before runtime lowering keeps this evidence even when a destination
subsequently becomes a BYREF argument. An arbitrary application BYREF call
does not establish a write.

The flag also covers generated identifiers with no physical binding extent.
No B, LOC or editable range is fabricated for a replacement token's logical
point. A parameter's compiler-inserted string/reference dereference is
distinguished from a pointer target by its actual declared/lvalue type and
parameter-variable attributes. Field, index and explicit pointer writes do
not mark the containing input variable. Existing ACC roles, alias and external
effect coverage remain partial rather than acquiring unsupported claims.

Direct-write storage belongs to the serial module observation lifecycle,
uses checked allocation under the identity limit and is released/reset with
the access arrays. Live G body-variable refresh publishes final zero/one
state before procedure storage is released. These optional observations
change no grammar, defaults, warning policy, runtime ABI or generated code.
Independent tests cover scalar/string/UDT copies, native destinations,
generated counters, shadowed locals, opaque calls, rejected BYREF counters
and byte-identical off/full/compact output on each selected backend.

## Accepted FOR counter identities

Full schema-27 output has optional `for-counter-identities` availability and
one `K symbol <variable-id> for-counter:<statement-id> local|existing` receipt
for each accepted FOR. The variable is the parser-selected counter before
initialization lowering; `local` describes a declaration made by that header.
Statement-specific keys preserve multiple loops using the same variable.
They are additive generic K properties, not new AST codes or record tags.

`LOC statement <statement-id> for-counter` identifies the captured counter
token where physical coordinates are supported. It is emitted after STE so
existing streaming readers have the required statement end. The corresponding
MR role records expansion ancestry for generated tokens without inventing a
physical binding range. Normal statement/body and G/H variable ownership
remain independent facts; a matching name alone is not a counter identity.
Compact bindings/expressions exports mark this capability unavailable.

Disabled/full/compact emission and scope/macro observations are verified on
GCC, GAS64 and LLVM. Existing BYREF-counter and explicit descriptor-modifier
grammar rejections remain unchanged. This observer neither changes loop
behavior nor adds alias or call-effect analysis.

## Parsed numeric suffix observations

Full models advertise `CAP module parsed-numeric-suffixes available`. Compact
models advertise it as unavailable and do not emit these observations. Schema
27 is unchanged. A module's global namespace owns optional K properties named
`parsed-numeric-suffix-ID`, where ID is a module-lifetime detail identity.

The escaped property value contains five tab-separated fields:

    source-context, configuration-context, macro-invocation-or-zero, native-dtype, exact-suffix

Only alphabetic suffixes consumed by the native numeric lexer are retained.
The parser emits a receipt when it constructs the numeric literal. Decimal
exponent letters and hexadecimal digits are not suffixes. Macro arguments
expanded before being discarded/stringified, inactive branches and inline
assembly operands do not become numeric-literal observations.

`LOC source-context source-ID property-name ...` attaches the original physical
token range when available. `MR symbol namespace-ID invocation-ID property-name`
attaches generated literal origins. Both use existing record domains so older
schema-27 clients can retain or ignore the properties without a format change.
Consumers must check the advertised coverage, identities and captured source
revision. A macro's replacement text alone does not prove parsed meaning.

## Numeric assignment destinations

Full models advertise `CAP module numeric-assignment-targets available`.
Compact models advertise it as unavailable. Accepted ordinary assignments,
numeric function-result assignments and scalar initializers attach two
properties to the original RHS expression:

    K expression expression-ID assignment-target-dtype raw-dtype
    K expression expression-ID assignment-kind assignment-or-initializer

The pair supplements the expression's own type. It must not replace `NT value`
or E's original dtype. The observer captures the RHS identity before assignment
conversion or TYPEINI lowering consumes its AST. `Y` supplies target-selected
widths, including native INTEGER. Primitive numeric scalar targets are covered;
pointers, enums, aggregates, user-defined LET, compound updates and generated
assignments are excluded. A valid reader requires both properties, an existing
expression and primitive target type, and consistent repeated values.

`CAP module numeric-function-result-inputs available` establishes that
`RETURN value` and `function-name = value` retain the parsed input before
result conversion. The actual result lvalue supplies the selected destination
type. BYREF returns store addresses and do not provide numeric conversion
receipts. The generated ABI result variable is never a named source destination,
including targets that implement aggregate returns through a hidden parameter.
Constructor calls and nonnumeric results do not acquire numeric properties.
Compact modes advertise this coverage as unavailable. A producer that omits
the capability provides unknown function-result coverage even when it supports
ordinary numeric assignments.

Schema 27 readers must accept expression-domain K properties to consume this
extension. Older readers that restrict K to symbols and nodes reject it. The
updated reference reader and linter reader validate the new domain explicitly.

## Named source assignment destinations

Full models advertise `CAP module source-assignment-targets available`.
Compact modes advertise it as unavailable. Accepted ordinary assignments,
compound updates and declaration initializers can retain the exact storage
symbol selected by source grammar:

    K expression expression-ID source-assignment-symbol symbol-ID
    K expression expression-ID source-assignment-kind assignment-or-initializer

This pair supplements the original RHS expression. It does not replace the
expression's own symbol, type or value. The target can be a source variable,
constant, parameter or field. A procedure-body parameter access can name its
compiler parameter variable; the corresponding `G` record provides the exact
source formal. Explicit pointer dereferences, property setters, temporaries and
other generated storage do not claim a named destination.

Readers require both properties, an existing target symbol in the same module,
and an accepted assignment kind. A compiler-origin variable is valid only when
it is the parameter variable of a retained source formal. Numeric assignments
can also carry the independent `assignment-target-dtype` pair described above.

## Original source assignment inputs

Full models advertise `CAP module source-assignment-inputs available`.
Compact modes advertise it as unavailable. Successful ordinary and compound
assignments retain typed `E` identities for both operands before the assignment
builder consumes, clones or converts their ASTs. The destination AST receives a
distinct typed identity at a nonphysical assignment-operator anchor. A member
lvalue can otherwise retain the identity of its parsed base expression, whose
type and symbol no longer describe the complete destination tree. Its earlier
parser expression remains available through the expression-source relationship;
the separate operator and destination origins remain authoritative for reporting:

    K symbol procedure-ID assignment-input:statement-ID:ordinal left-E<TAB>right-E<TAB>kind<TAB>code<TAB>selection<TAB>target-S
    H symbol procedure-ID symbol procedure-ID assignment-input:ordinal statement-ID

The six payload fields are percent escaped in the serialized TSV. `kind` is
`copy` or `compound`. A copy uses `assign`; a compound update uses the normal
operation code, such as `add` or `concatenate`. `selection` is `builtin` with
target zero, or `overloaded` with the selected operator procedure identity.
For a compound update, this is the arithmetic operation selected before the
final store. A subsequent LET overload remains represented by the native call
graph and does not replace that arithmetic target in this input receipt.
These observations describe parser assignments. Declaration initializers,
function result assignments and destructuring destination slots retain their
existing independent receipts and are not included in this count yet.

Every observed statement closes with a count, including statements with no
ordinary or compound assignments:

    K symbol procedure-ID assignment-count:statement-ID count
    H symbol procedure-ID symbol procedure-ID assignment-count statement-ID

The count follows `STE` and all of that statement's input properties. Ordinals
are contiguous from one; zero-input statements have no input properties. The
compiler bounds each count at 4,718,592. Readers bound their own work and
storage by the actual row inventory rather than allocating from that count.

The operator token has `LOC statement statement-ID assignment-operator:ordinal`
or an `MR` attachment with the same role. Physical operator locations are
emitted while their statement is active; this specific role can precede `STE`.
The source context must belong to the statement's module. Macro operators use
their captured invocation instead of invented physical coordinates. A newly
observed destination `E` may use a logical operator anchor; its physical flag
is false, so consumers must use the separate operator or statement origin for
reporting.

Both readers require complete statement counts, a property/marker bijection,
the original operator origin, same-module procedure ownership and exact
`OWN expression` membership for both operands. An overloaded target must name
an operator signature in that module. These facts do not establish storage
equivalence, purity, adjacent execution or safe source edits by themselves.

## Original assignment storage trees

Full models advertise `CAP module assignment-storage-trees available` and
retain the two original typed trees of every accepted assignment input:

    K symbol procedure-ID assignment-storage:statement-ID:ordinal left-root<TAB>right-root<TAB>node-count
    H symbol procedure-ID symbol procedure-ID assignment-storage:ordinal statement-ID
    K symbol procedure-ID assignment-tree:statement-ID:ordinal:node-ID payload
    H symbol procedure-ID symbol procedure-ID assignment-tree:ordinal:node-ID statement-ID

Each node payload has 16 percent-escaped fields: raw class, raw dtype,
subtype symbol, selected symbol, conceptual operator, operator options, byte
offset, index scale, conversion flag, float-narrowing flag, constant-conversion
flag, constant kind, constant value, left child, right child and coverage.
Coverage is `complete` or `opaque`. Unsupported operations retain an opaque
typed leaf. Numeric power calls preserve their selected base and exponent
when the parser receipt identifies built-in arithmetic; unrelated calls stay
opaque. This distinguishes actual operations without interpreting callee names.

An `OFFSET` address is a leaf atom identified by its symbol and byte offset.
The executable AST retains an original operand for address optimizations,
but that operand is not a separate computation in the metadata forest. Both
child identities of an exported address atom are zero. Procedure pointers
and static scalar/array addresses use the same representation; exporting a
backend optimization child would violate the forest's atomic node contract.

Node identities are local to one assignment pair and contiguous from one.
Children follow their parent identities. The two roots own disjoint trees;
every node must be reachable exactly once. Each pair is bounded at 65,536
nodes, with opaque leaves at depth 64. These metadata trees are independent
of executable `N` roots, which optimization can remove for a self-copy.

`LOC` or `MR` with role `assignment-destination:ordinal` retains the destination
opening token. This role can precede `STE`; legacy LET starts at its operand,
and macro destinations retain their invocation origin. Both readers validate
the property/marker bijection, original typed roots, complete input coverage,
module ownership and destination origins. Compact modes publish none of these
trees and advertise the capability as unavailable.

Constant IDX offsets can absorb the entire index. Its metadata retains an
explicit zero index child in that case. This is an observation-only node;
the executable AST is unchanged.

Full models also advertise `assignment-initializers available`. Scalar DIM,
VAR and STATIC initializers use assignment-input kind `initializer`, captured
before type checking converts the original value. These require a declaration
statement and built-in assignment. Arrays, reference aliases and aggregate
initializers retain their separate contracts.

## Original LET destination inputs

Full models advertise `CAP module let-destination-inputs available`. Each
accepted modern LET write uses assignment-input kind `let` and the existing
original storage forest. The selected operation remains built-in or overloaded.
Its parser-owned slot is recorded as:

    K symbol procedure-ID let-slot:statement-ID:assignment-ordinal field-slot<TAB>field-symbol
    H symbol procedure-ID symbol procedure-ID let-slot:assignment-ordinal statement-ID

Field slots follow declaration order and count omitted destinations. Assignment
ordinals count actual writes only. Both readers require one slot property and
marker per LET input, increasing slots within the statement, the original RHS
field symbol and the same module. LET statements use the pointer-or-assignment
parser route. Each invocation bounds destination slots at 65,536. Compact modes
advertise this capability as unavailable and publish no LET inputs.

Equal destination trees do not prove equal addresses when an index or pointer
loads mutable storage between writes. Consumers must establish address stability
before treating repeated trees as the same destination.


## Original formal default inputs

Full models advertise `CAP module formal-default-inputs available`. Compact
modes advertise it as unavailable. When a source formal accepts an optional
default expression, its symbol retains the original parsed E identity before
the optional-value tree is cloned, converted or folded:

    K symbol parameter-ID formal-default-expression expression-ID

The parameter's `G` record remains authoritative for its procedure, ordinal,
passing mode and optional flag. Its existing `H ... default-initializer` edge
describes the retained AST node. The new K property describes the original
source input, which can differ after conversion. Variadic parameters and
omitted caller arguments do not produce this property. Readers require a
source parameter, an optional non-variadic G slot, the default-initializer
relationship and an expression from the same module.

Built-in conversion intrinsics also retain `EX cast` links to their original
operands before constant conversion destroys those nodes. Explicit CAST uses
the same operand relationship. These facts describe the selected operation;
they do not infer a programmer's intended rounding policy.
Full models advertise these original operand links through
`CAP module explicit-cast-inputs available`; compact modes mark it unavailable.

## Selected size-query inputs

Full models advertise `CAP module size-query-inputs available`. Compact modes
advertise it as unavailable. LEN and SIZEOF can discard an unevaluated operand
and fold the result into a constant. The parser preserves the selected input
in five expression K properties:

    size-query-kind       len or sizeof, as originally parsed
    size-query-dtype      original input raw dtype
    size-query-subtype    nominal symbol ID, or zero
    size-query-operand    original expression ID, or zero
    size-query-input      type, expression or array

The array kind distinguishes an indexless array's total storage from a scalar
pointer query. An indexed array element remains an expression. Type-only forms
have no operand expression. LEN overloads retain their selected nominal input;
the observer does not convert them into built-in storage queries. An operand
identity describes the parsed expression, not its runtime evaluation. SIZEOF
can observe a function call or dereference that it never executes.

Readers require the complete property set, an existing expression in the same
module, valid input type/subtype and operand identities, and consistent repeated
values. Expression K support is required, as for numeric assignment receipts.
The observer leaves normal code generation unchanged and excludes inline
assembly's size-query grammar. Existing AST expression association chains also
retain contributing query provenance through precedence unwinding and folding:

    H expression result-ID expression original-query-ID size-query-source 0

These links describe an original query contributing to the observed parser
result, not equal values. A folded operation can reuse an operand allocation.
The original query precedes its result and belongs to the same module. Readers
require its complete input receipt. Module-owned ID storage and a bounded
association scan preserve ownership and reject resource exhaustion explicitly.

## Unevaluated query parser intervals

Full models advertise `CAP module unevaluated-query-inputs available`.
Compact modes mark it unavailable. TYPEOF and SIZEOF discard parsed operands,
including folded casts and nested call arguments which the surviving AST can
no longer reach. The parser records the complete expression-ID interval issued
while accepting each query input:

    K expression input-ID unevaluated-query-input 1
    K symbol namespace-ID unevaluated-query-range-detail-ID first-ID%09last-ID%09typeof|sizeof

The second payload has three tab-separated fields, escaped as usual on the
wire. `typeof|sizeof` denotes one query kind. The owner is the module's global
namespace. Every ID from first through last must exist in that module and
retain its immutable input marker. Nested queries can repeat a marker and
have distinct range identities. Empty intervals produce no group.

Readers reject orphan markers, missing interval members, invalid bounds,
foreign owners, duplicate ranges and unsupported query kinds. The compiler's
one-million-expression limit bounds every interval; reader work limits also
bound overlapping nested intervals. These observations describe parsing roles
without changing AST nodes or generated code. Ordinary dynamic-string LEN
inputs remain evaluated and do not acquire these TYPEOF/SIZEOF markers.

## Selected target wide literal prefixes

Full GCC models advertise `c-target-wide-literal-prefixes` as available.
Full GCC, GAS and GAS64 models also advertise `target-wide-literal-prefixes`.
The original C capability remains available only for GCC, so older readers
retain its existing meaning. Compact modes and unsupported backends mark the
general capability unavailable. Each literal WSTRING variable retains three
symbol properties:

    literal-target-wide-unit-bytes  1, 2 or 4
    literal-target-wide-kind        terminated or unterminated
    literal-target-wide-prefix      zero or more eight-digit uppercase hex units

The prefix stops before the first null unit. GCC uses its literal decoder and
selected target width. GAS and GAS64 decode the actual octal byte stream
returned by their shared HESCAPEW emitter into target x86 WCHAR units. They
append a complete zero WCHAR after that stream. The original `C wide-units`
payload remains separate: host wide units do not establish the runtime target
representation.
For example, a supplementary scalar uses a surrogate pair on Win32 but one
unit on a target with four-byte WSTRING units. Invalid scalars retain the
backend's actual emitted representation rather than an assumed replacement.
Backend differences remain visible. For example, GAS retains both explicitly
escaped surrogate units on a UTF-32 target, while the C builder's stored
literal length can limit that same input to its first unit. The observations
do not normalize or change those emitted bytes.

Readers require all three properties on a literal variable, its original
wide value, the module capability and matching primitive WSTRING width.
Each prefix unit must be nonzero and fit the selected width. Payload and
cumulative work limits bound validation. Either available capability establishes
coverage. This observation leaves C and assembly emission unchanged and does
not infer the contents of mutable wide storage.

## Accepted SELECT CASE inputs

Full models advertise `select-case-inputs` as available. Compact models mark
it unavailable. The parser retains accepted selection and clause ownership
before lowering consumes the operand trees. Properties are attached to the
owning procedure, or the global namespace when no procedure owner exists:

    select-case-input:construct-ID
        header-statement-ID, original-selector-expression-ID, selected-storage-symbol-ID, normal|constant
    select-case-clause:statement-ID
        construct-ID, clause-ordinal, else-flag, alternative-count
    select-case-alternative:statement-ID:alternative-ordinal
        construct-ID, value|range|is, original-comparison-operation, first-expression-ID, last-expression-ID, last-flag
    select-case-end:construct-ID
        clause-count, else-flag

Each payload is tab-separated and escaped on the wire. Ordinals start at one.
Ordinary value and IS alternatives have no last-expression ID. Ranges retain
both original bounds. ELSE clauses have no alternatives and must be final.
The original comparison operation uses FBC's AST relation codes 45 through 50;
value and range alternatives use equality code 45. The last flag retains the
parser's branch-lowering choice, including its relevance to floating comparisons.
AS CONST preserves original inputs before integer conversion and jump-table bias.

The SELECT construct, accepted SELECT/CASE statements, original E identities,
their OWN relationships and selected storage must belong to the same module.
SELECT and CASE statements retain the procedure owner of their SELECT construct;
using another procedure's statement or repeating an identity under another owner
does not form a complete observation group. Wire property order is independent
of parser clause order, which is defined by the accepted statement IDs and ordinals.
End counts distinguish a complete selection from missing clauses or alternatives.
The ordinary parser's 1024-entry table is checked before indexing; AS CONST
retains its separate 8192-slot jump-table limit. These facts describe grammar
ownership and selected storage, not inferred side effects or constant coverage.

Full models additionally advertise `select-case-lowering-inputs`. Compact models
mark it unavailable. Every ordinary alternative then has one selected comparison
receipt, or two for a range. Every AS CONST alternative has a converted constant
receipt, and its SELECT has a final table receipt:

    select-case-comparison:statement-ID:alternative-ordinal:bound-ordinal
        construct-ID, branch-operation, jump|fallthrough, scalar|narrow|wide|unicode|unclassified,
        selected-left-dtype, selected-right-dtype, selected-left-expression-ID, selected-right-expression-ID
    select-case-constant:statement-ID:alternative-ordinal
        construct-ID, case-conversion-dtype, converted-first-value, converted-last-value, initial-bias
    select-case-table:construct-ID
        case-conversion-dtype, selected-storage-dtype, final-bias, span, occupied-slot-count

Selected comparison operands have logical E anchors and belong to the CASE
statement. Scalar observations occur after FBC's operand coercion. Text observations
occur before the comparison becomes a runtime call followed by an integer test.
The selected dtypes describe the actual operational types, which can differ from
the E snapshot type for character dereferences or bit fields. Generated operand
snapshots keep distinct identities even when two casts have the same visible E
shape. They do not introduce a parsed binary EX operator for CASE grammar.

`jump` means that the emitted relation accepts this alternative; `fallthrough`
means that it rejects the alternative. Range lower bounds use a less-than
failure branch. Upper bounds use greater-than failure for the last alternative,
or less-than-or-equal success otherwise. The same last-alternative inversion
applies to value and IS clauses. Consumers must preserve this disposition for
unordered floating inputs instead of assuming a negated relation has the same
meaning. Overloaded or recursively coerced UDT comparisons retain an explicit
`unclassified` receipt with zero types and operand IDs.

Converted AS CONST values and biases are canonical unsigned 64-bit decimal
bit patterns. Negative constants retain sign extension; these values are not
32-bit wire identities. Subtraction of a bias uses modulo 2^64 arithmetic.
The initial bias is the first converted value minus 8192, before final table
rebiasing. The final bias and span describe the actual selected table. Its
occupied-slot count excludes gaps. An ELSE-only table has zero bias, span and
slots. Complete readers reject missing bounds, mixed modes, foreign operand
owners, duplicate slots, out-of-range conversions and inconsistent table totals.

## Parsed addresses and storage families

Full models advertise `parsed-pointer-addresses` and `parsed-storage-families`
as available. Compact models advertise them as unavailable. These additive
schema-27 properties preserve parser selections before lowering consumes the
original operands or turns storage operations into runtime calls.

Accepted built-in `@`, `VarPtr` and `StrPtr` results retain five properties:

    K expression result-ID pointer-address-kind address-of|varptr|strptr
    K expression result-ID pointer-address-dtype original-input-dtype
    K expression result-ID pointer-address-subtype original-input-subtype-or-zero
    K expression result-ID pointer-address-operand original-expression-ID
    K expression result-ID pointer-address-temporary 0|1

The input precedes its result and belongs to the same module. The temporary
flag identifies storage backed by a compiler temporary or a constructed
temporary. Zero means that temporary storage was not established. It is not
a lifetime guarantee. Built-in addressing is observed after overload selection;
an overloaded address operator does not acquire these built-in properties.
Procedure addresses continue to use their ordinary typed expression facts.
As with size queries, an observed address in an unevaluated operand does not
prove runtime execution. The observer walks only the selected storage base,
with checked depth and cumulative work limits.

Each accepted `New` attaches seven properties to its canonical pointer temporary:

    K symbol temporary-ID memory-new-kind scalar|array
    K symbol temporary-ID memory-new-dtype selected-pointee-dtype
    K symbol temporary-ID memory-new-subtype selected-pointee-subtype-or-zero
    K symbol temporary-ID memory-new-elements unsigned-count|unknown
    K symbol temporary-ID memory-new-clear 0|1
    K symbol temporary-ID memory-new-placement 0|1
    K symbol temporary-ID memory-new-placement-operand expression-ID-or-zero

The count is the compiler-selected constant element count after conversion,
when available, bounded by unsigned 64-bit storage. It is not a guessed heap
extent. The pointee type must agree with the temporary's pointer type. Clear
records the selected initialization mode; placement records an explicit target
address. The original placement pointer expression is retained before lowering;
nonplacement construction has a zero operand identity. Its module and pointer
type must agree with the parsed placement flag. User-defined allocation operators retain this parsed selection without
acquiring a claim about their allocation behavior.

Accepted `Delete` retains `K expression original-operand-ID memory-release-kind
scalar|array` before destruction and release lowering. A generated runtime free
call alone cannot distinguish `Delete` from a parsed `Deallocate` call. Consumers
must follow original expression and statement identities rather than generated
procedure names to make that distinction.

Readers require complete property groups, valid domains and types, consistent
repeated values, and identities in the same module. Observers retain no AST
ownership and do not change generated code. Regression checks cover all six
source encodings on Win32, Win64 and Linux x64, byte-identical disabled/full
generation, compact availability and rejected incomplete receipts.

Full models also advertise `parsed-expression-origins`. An expression can
retain its immediate earlier parser observation using:

    H expression result-ID expression predecessor-ID parsed-expression-source 0

The predecessor is a contribution on the same surviving AST allocation,
including precedence unwinding and folding. It is not an equivalent value or
storage alias. A single checked predecessor per result keeps this extension
linear in the number of observations. Chaining these links lets a consumer
recover an original address operation inside an unevaluated size operand.
Readers reject self/forward links, foreign-module identities and nonexpression
domains. Compact models mark this capability unavailable.

Full models advertise `parsed-macro-expressions`. Replacement token positions
can run backwards relative to physical caller positions. Typed expression
observations therefore use the actual invocation name as a logical anchor when
available, with E physical zero. MR records retain the consumed macro origins;
EX retains its own operator token location. Distinct operations at the same
invocation are distinguished in adjacent-fact deduplication by parser observation
identity. This anchor never advertises editable expansion bytes.

Invocation snapshots contain fixed LEX_LOCATION storage, are module-owned and
released at reset. Monotonic IDs support binary lookup; ancestor traversal is
limited to 64 steps and all lookup work is bounded by 8,388,608 comparisons.
Allocation and work exhaustion fail the model rather than publishing guesses.

Full models also advertise `parsed-compound-operators`. The assignment parser
captures the original op= inputs. The AST builder observes its selected binary
result before assignment conversion and before tree optimization consumes it.
E uses a logical operator anchor, EX retains the actual written operator range,
and accepted primitive numeric targets use the existing assignment receipt.
The original astNewSelfBOP calling interface remains intact; an explicit parser
entry point supplies observations without hidden global parser state. Neither
observer retains AST ownership or changes generated target code. Compact models
mark both capabilities unavailable.

Full models advertise `selected-numeric-operands`. For accepted binary operations
on primitive numeric inputs, four expression K properties retain the operands
chosen by the compiler after coercion and before constant folding or shift-count
normalization:

- `numeric-selected-left-dtype` and `numeric-selected-right-dtype`
- `numeric-selected-left-expression` and `numeric-selected-right-expression`

The selected E observations retain the converted types and any compiler-known C
values. EX continues to reference the original operands. Each selected E belongs
to the same module and precedes the result; its range is a logical operator anchor,
not editable source. This distinguishes comparison operand types from the final
Boolean result without requiring consumers to reproduce integer promotions.
Readers require the complete group and reject foreign, forward, nominal or pointer
inputs and inconsistent selected types. Compact models mark the capability
unavailable. The observer borrows AST inputs without retaining ownership, and the
original astNewBOP interface remains available for existing callers.

Full models advertise `parsed-numeric-literals`. The numeric-atom parser records
four expression K properties: `numeric-literal-kind` (integer/float),
`numeric-literal-base` (decimal/hex/octal/binary), `numeric-literal-text` and
`numeric-literal-text-complete` (0/1). These belong to the observed typed E/C
literal. A named constant or folded calculation does not inherit literal origin.
Canonical token text excludes suffixes and may normalize leading zeroes or the
exponent marker. It does not advertise original spelling. Text at or above the
lexer's 64-character numeric limit is marked incomplete for exact-decimal proofs.
The wire bound is the existing 1024-character token buffer. Both readers enforce
complete, consistent groups, module ownership and radix character domains;
consumers can impose stricter mathematical parsing for a particular proof.
Parsed directive conditions are observable; skipped directive bodies are not.
The observer does not change AST ownership or generated code. Compact modes mark
this capability unavailable.

Selected numeric operands also cover the primitive Boolean domain. Its Y
entry describes byte storage while its semantic values are normalized to -1
and 0. Boolean storage is not an unrestricted signed-byte integer range.

Parsed-pointer-dereferences retains a complete expression K pair:
pointer-dereference-operand and pointer-dereference-count. Full exports with
`pointer-access-origins` also emit an independent `H` relation from the result
expression to its original operand, with role `pointer-dereference-input` and
the dereference count in its final field. Readers require matching properties,
source statement ownership and one origin for every group when this capability
is available. Earlier producers remain readable without promising this coverage.
The parser records
the typed pointer input before astBuildMultiDeref can cancel an address or
consume its AST. The result retains its own E range. The count is 1 through 8,
does not exceed the input's pointer depth, and agrees with the result type and
nominal subtype. Input identities are earlier and belong to the same module.
Implicit UDT conversions to pointers do not establish this observation.

Procedure-prototype-statements retains symbol K properties named
procedure-prototype-statement-<statement-id>, with that statement ID as value.
Each accepted prototype retains its canonical procedure owner and actual ST
identity independently of DCL coordinates. A wholly expanded signature may
have no editable DCL range; its statement's MR/MI records still identify the
real invocation. Repeated prototypes retain independent statement keys.
Both readers check domains, class, key/value agreement and module ownership.
Both new capabilities are unavailable in compact models.

Parsed-pointer-indexes retains pointer-index-operand and pointer-index-index
as a complete expression K pair. Both inputs are earlier E identities from the
same module. The first has pointer type; the second is the numeric index before
integer conversion and byte scaling. Only built-in pointer indexing supplies
this receipt. Array indexing, string indexing, overloaded [] and inactive
source do not. A subsequent field selection can change the result type, so the
receipt does not assert that the final E type equals the indexed pointee type.
Neither AST pointers nor borrowed source buffers survive the observation.
Full exports provide this capability; compact exports mark it unavailable.
With `pointer-access-origins`, the result also owns a `pointer-index-input`
relation to the original pointer expression. Its final field is the original
index expression ID. Both readers check agreement with the property pair,
backward identities and common accepted statement/module ownership. The origin
and property group must cover each other exactly. Compact exports advertise
`pointer-access-origins` as unavailable and emit neither origin family.

Selected-call-argument-inputs retains the original caller expression on each
accepted argument before formal conversion and later AST optimization. The
node K property call-argument-expression names its original E identity. Its
argument node retains the selected formal symbol and actual call ownership.
Omitted/default arguments have no caller input receipt. The argument stores an
observation identity without retaining or borrowing the original AST pointer.
Both readers check node class, non-default status, formal/call ownership, module
closure and consistency with expression links. Cached owners and traversal
budgets bound validation of linked argument lists. Full exports provide this
capability; compact exports mark it unavailable. This observes arguments and
does not assert that an external procedure has any particular runtime effect.

Full schema-27 exports advertise `scalar-for-step-inputs`. Each accepted
numerical FOR counter has `K symbol <id> for-step-explicit:<statement-id> 0|1`
and `for-step-expression:<statement-id> <expression-id>` observations. An
implicit step has expression zero. An explicit step identifies its original
parser expression before counter-width and signedness conversion, with the same
module and statement owner as the `for-counter` receipt. The same variable can
control several statements. Pointer counters and UDT iteration operators have
different contracts and do not use this numerical receipt. Compact exports mark
the capability unavailable. Independent compiler checks passed 20 cases on
Win32, Win64 and Linux x64 in six encodings, with byte-identical generated C.

Full schema-27 exports advertise `file-transfer-inputs`. An accepted selected
GET/PUT runtime call has three expression K properties: `file-transfer-kind`
(`get` or `put`), `file-transfer-storage` (`scalar` or `array`), and
`file-transfer-operand` (its earlier original E identity). The operand preserves
the typed object before BYREF AS ANY or array-descriptor lowering. Whole arrays
retain their NIDXARRAY wrapper; individual elements are scalar inputs. Scalar
String overloads transfer characters, so a receipt does not assert that a
descriptor or a pointed-to allocation was transferred. Call anchors use the
last accepted token when a statement intrinsic has closed its expression range;
the original operand has its own precise range.

Both readers validate complete groups, selected runtime families, input shape,
module/statement ownership and full coverage of surviving selected call nodes.
Source-expression links to executable N snapshots distinguish actual transfers
from calls parsed in unevaluated SIZEOF inputs. Compact exports mark this
capability unavailable. Compiler observation checks passed 20 cases across
Win32, Win64 and Linux x64 in six encodings with byte-identical generated C.

Full models additionally advertise `pointer-index-lvalues`. Built-in pointer
index receipts include accepted assignment targets and compound writes, even
when those enter variable parsing without an active cExpression range. The
parser supplies its observed prefix anchor for that path. Original pointer and
index identities are retained before scaling; source-expression associations
survive target cloning and assignment lowering. Ordinary arrays, string
indexing and overloaded indexing do not establish these receipts. Compact
models mark this coverage unavailable. The expanded pointer observation suite
passed 56 cases across Win32, Win64 and Linux x64 in six encodings, including
store-target links and byte-identical generated C.

Full models additionally advertise `scalar-for-step-sites` and
`enum-for-step-inputs`. Explicit scalar STEP clauses have a compiler-observed
`LOC statement <statement-id> for-step ...` location, or a macro reference
with that role when the clause is expanded. A macro invocation does not create
an editable STEP range. Enum counters use the same complete input receipts as
ordinary scalar counters. Omitted clauses have neither STEP location form.

`scalar-for-bound-inputs` retains symbol K observations named
`for-start-expression:<statement-id>` and `for-limit-expression:<statement-id>`.
They preserve the original typed input before conversion to counter storage.
Each belongs to the same module and FOR statement as its counter receipt.

`scalar-for-selected-steps` retains `for-step-selected-dtype:<statement-id>`
and `for-step-selected-expression:<statement-id>`. The latter names the selected
converted constant E/C value, or zero for a dynamic step. An omitted step
selects constant one. A known original step must have a selected constant.
The selected constant has a logical FOR anchor rather than an invented physical
expression range. Width and signedness reflect actual counter conversion:
for example, STEP 0.4 becomes integer zero and Byte STEP 128 becomes -128.
Compact models mark these capabilities unavailable. Independent compiler
checks passed 20 cases across Win32, Win64 and Linux x64 in six encodings,
with byte-identical generated C and converted enum/byte step coverage.

Full models advertise `parsed-string-intrinsics`. Parsed CHR, WCHR, UCHR,
MID, TRIM, LTRIM and RTRIM results have complete expression K observations named
`string-intrinsic-kind`, `string-intrinsic-count`, `string-intrinsic-any` and
`string-intrinsic-argument-<ordinal>`. Ordinals start at one and identify the
  original typed inputs before literal folding or runtime conversion. CHR inputs
  therefore retain values outside the selected byte range. MID records only its
  two or three written arguments, so an omitted length remains distinct from the
  synthetic runtime default. ANY identifies the parser-selected character-set
  form, rather than an inferred pattern spelling.

Each result also has an H relation from its module namespace with role
`parsed-string-intrinsic`. This preserves occurrence coverage when folding
turns the entire operation into an ordinary literal. Both readers require the
complete group and marker, earlier input identities, common module and
statement ownership, and a compatible selected runtime or literal result.
Compact exports mark the capability unavailable. Independent compiler checks
passed 20 cases across Win32, Win64 and Linux x64 in six encodings, including
macro anchors, decoded escaped patterns and byte-identical generated C.

Full models also advertise `parsed-string-format-inputs`. STR and WSTR reuse
the complete string-intrinsic group and module marker, with kind `str`,
`str-qb` or `wstr`, one original argument and ANY zero. The QB kind records
the dialect's numeric padding convention. Capturing the argument before
lowering preserves named constant identities even when the formatter consumes
its AST and returns literal storage.

Formatting observations describe parser inputs. They do not establish purity:
accepted string passthroughs and overloaded conversions can also produce the
result. Consumers must separately prove selected call effects and stable reads.
Both readers require the new capability, the complete group, an earlier input
with the same module and statement owner, and a string result type.

Full models advertise `string-initializer-targets`. An accepted fixed ZString,
WString or String element initializer retains expression K properties named
`string-initializer-symbol`, `string-initializer-dtype` and
`string-initializer-bytes`. The symbol is the selected variable or field, the
type is its original full dtype, and the byte count is one element's declared
storage. ZString and WString capacities include terminator storage; fixed String
has its own padding semantics. Array dimensions do not multiply the element
capacity. BYREF binding initializers and primitive type-name spelling do not
establish character-buffer initialization.

An H relation from the target symbol to the original expression, with role
`string-initializer`, retains occurrence coverage after TYPEINI lowering or
static emission consumes the original tree. Readers require the complete group
and marker, matching target storage, module closure and accepted statement
ownership. Compact models mark the capability unavailable. Compiler checks
passed 20 cases across Win32, Win64 and Linux x64 in six encodings, including
shared objects, record fields, array elements, macro literals and unchanged
generated C.

### Native expression recovery steps

`native-expression-recovery-steps` currently advertises partial coverage in
full and expression exports, and unavailable coverage in bindings exports.
The parser observers cover selected replacement roots in expressions,
declarations, initializers, argument/result handling, intrinsics and control
statements, including cases where a missing operand returns the existing
prefix. This does not claim complete coverage of every root, skip, type,
symbol or statement recovery route.

`K module <module-id> native-expression-recovery:<ordinal>` contains seventeen
inner tab-separated fields: kind, native parser function, native compiler
source file, native compiler line, owning statement, source context,
configuration context, current native error count, root-present flag, root
class, root datatype, observed source filename, displayed source line and
column, physical source line and column, and physical-point flag. The parser
function, compiler filename and source filename have inner byte escaping;
the whole K field has its ordinary outer escaping. The datatype follows the
selected native or stable-v1 type ABI. Compact expression output has no
configuration records and retains zero in that context field.

Kinds are `replacement-constant`, `replacement-zero`, `retained-prefix` and
`replacement-expression`. A string-literal or dereference replacement can
have a nonconstant root class; its actual common fields are copied without
reading a constant-value union.
The observer returns exactly the pointer supplied by the parser and copies
only the root's common class/type fields. It neither constructs a replacement
nor keeps a node pointer alive. A null root has class zero and the invalid
datatype sentinel. A later optimizer node is not identified from this birth
snapshot. The statement relationship identifies potentially affected source
expressions, while the module's native outcome remains authoritative.

The module also requires one `native-expression-recovery-count` K property,
including zero when none of the observed routes ran. Events are dense and
bounded to 100,000 per attempted module. Discarded module buffers discard their
events, reset clears their count, and lexer probes and disabled observation
produce none. In particular, the normal null procedure pointer produced for
an abstract method is not a recovery event. The supplied reader checks
counts, event kinds, root classes, source/configuration/statement ownership,
byte fields and physical points, and marks associated expressions
recovery-affected without claiming execution or final AST identity.

### Native source validity boundaries

`native-source-validity` records the parser's statement outcomes in every
export mode. It does not change what an END or RECOVERY footer means.
`K module <module-id> native-statement-open:<statement-id>` copies the error
counter when the statement observer opens. The matching
`native-statement-close:<statement-id>` contains the comparison error counter
supplied by the grammar caller, the final error counter, parser route and
native outcome. These two opening counters have distinct meanings and are
not silently substituted for each other. Parsed outcomes require equal
comparison/final counters, recovered outcomes require a change, and unmatched
routes remain explicitly unmatched even without a new reported diagnostic.

`native-source-validity-counts` contains eight inner values: `native-parser`,
statement opens, statement closes, current statement stack depth, compound
opens, compound closes, current compound stack depth and final native error
count. Counts include zero and must agree exactly with ST/STE and BLK/BEND
receipts. A retained accepted module cannot have unfinished native boundaries.
A recovered module can describe an unfinished statement or compound without
inventing its ending. The final error count agrees with the module's native
diagnostic summary. Missing or recounted status rows cannot silently turn a
failed boundary into an accepted one.

The supplied reader exposes statement/construct `failure_regions` with their
actual opening and ending location records, or an explicit absent end when
unfinished. These are native points and boundaries, not extrapolated byte
ranges. A diagnostic reported outside a statement has its source and displayed
line with no asserted physical extent. Rejected modules keep surrounding
expressions provisional, and a physical source coordinate alone is never
proof of valid semantic state.

### Type choices and transient declarations during recovery

`native-type-recovery-steps` and `native-symbol-recovery-steps` currently
advertise partial coverage in full and expression output, and unavailable
coverage in bindings output. They record explicit fallback branches, including
primitive replacements, pointer substitutions, discarded explicit types,
generated recovery names and anonymous mock parameters. Ordinary inferred
default types and legal quirk-keyword enum members are not recovery events.

`K module <module-id> native-type-recovery:<ordinal>` has fifteen inner fields:
kind, selected datatype, native parser function, native compiler filename and
line, owning statement, configuration, current error count, then a seven-field
source point. The point is filename, source-context ID, displayed line and
column, physical line and column, and physical flag. Kinds are `replacement`,
`pointer` and `discarded`; a discarded type uses the invalid sentinel. The
selected datatype follows the requested native or stable-v1 ABI. The observer
returns exactly its input type bits. It does not inspect subtype or length,
which following assignments in the recovery branch can still replace.

`native-symbol-recovery:<ordinal>` has twenty-three fields: kind, present flag,
native symbol class, datatype, byte length, native attribute bits, procedure
attribute bits, status bits, copied name and copied owner name, then the same
thirteen-field native site/source group. `mock-parameter` snapshots the actual
new parameter and returns its exact pointer. `generated-name` records only the
chosen fallback spelling; its symbol-present flag is zero and its class,
length and flags are zero with invalid datatype. A generated name does not
create a source binding or a stable symbol identity. No native pointer is
retained. Names and site filenames/functions have independent inner byte
escaping before the K value receives ordinary outer escaping.

Each family requires a dense module count, including zero, and is bounded to
100,000 observations per module. The reader validates type choices, transient
classes, payload absence, context ownership, source points and exact closure.
Expressions owned by affected statements remain recovery-affected. Explicit
R markers and native module outcomes remain the overall validity boundary;
these observations do not certify symbols from a rejected module.

### Shared parser token skipping

`native-token-skip-steps` declares partial coverage in full and expression
exports. Bindings output omits it. The observation covers actual calls to the
shared `hSkipUntil` helper, including the `hSkipStmt` macro. It does not claim
that every skip is a failed statement, or that every parser recovery route
uses this helper. Expression validity still uses the native attempt and
statement outcomes rather than assigning error status from a skip alone.

`K module <module-id> native-token-skip:<ordinal>` contains twenty-seven
inner fields: requested token, eat-request flag, lexer flags, stop-on-comma
flag, native skip-call count, stopped token, consumed-stop flag, remaining
parenthesis/brace nesting, owning statement, configuration, native error count
before and after, two seven-field points, and stop reason. Each point is source
filename, source-context ID, displayed line and column, raw physical line and
column, and physical flag. Filenames have inner byte escaping and the whole
K value has its usual outer escaping. Compact configuration IDs remain zero.
The points are copied directly from tokens already fetched by the original
helper. They do not call the identifier-hint-producing location accessor.

Reasons are `target`, `end-of-line`, `end-of-file`, `statement-boundary` and
`comma`. The count measures actual calls to the native token-skipping callback,
including the stop token only when it was consumed. EOF never gets consumed,
even when requested with the eat flag. A comma only stops at nesting zero;
parentheses and braces follow the native helper's shared depth counter. These
are observations of the helper's actual policy rather than reconstructed token
lists or invented physical source ranges.

A dense `native-token-skip-count` receipt, including zero, closes each module.
The producer bounds observations to 100,000 per module and resets with the
existing module recovery collector. The independent reader requires count,
context, source, delimiter, nesting, consumption and terminal-state agreement.
The production helper test compiles its exact current body with a controlled
lexer and independently checks token consumption, fetch counts, probe/off
omissions, nested delimiters, comma stopping and EOF handling.

### Diagnostics for rejected modules

The `reported-diagnostic-contexts` capability applies to the invocation and
adds `DC` and `DP` to `FBCDIA`. The shared semantic model capability adds
`K diagnostic <DI-id> reported-context` and ordered `reported-parameter:<n>`
properties in full, bindings and expression output. Diagnostic and module IDs
have their own metadata domains; they are not symbol or expression IDs.

The original reporter-policy field group contains twelve tab-separated values:
reporter initialized, formatting option bits, source excerpt requested,
native error count at observation, warning level, error limit, promoted
warning flag, parameter-frame count, language ID, backend ID, target ID and
active lexer flag. The error reporter observes the counter before increment;
a promoted warning observes it after increment. The separate error-limit
notice does not increment it. These fields describe native reporting policy,
not whether console formatting found a line to print.

The `reported-warning-levels` capability extends that group with a thirteenth
integer: the selected native warning catalog level, or -1 when no warning
level was supplied. Errors require -1. Known catalog levels are 1 through 3;
they must satisfy the separately captured configured threshold. Native warning
reporting copies the selected table entry after filtering, so consumers can
compare actual policy without parsing the printed warning number. Legacy
context artifacts without this capability retain exactly twelve fields.

Parameter frames preserve the reporter's outer-to-inner list and the names
it was actually given. Missing provided spellings remain empty; they are not
inferred by parsing the formatted message. K parameter groups contain the
frame ordinal, token, parameter ordinal, provided spelling, procedure name,
owner name and kind. Their three name fields are escaped before joining the
inner group, then the outer K value is escaped normally. DP fields have only
their ordinary field escaping. Both transports recover identical original
bytes, including literal percent and control bytes. Native symbol pointers
are copied immediately and never retained by this observer.

The independent `diagnostic-attempt-lifetimes` capability requires one `ME`
for every attempted module. A language restart can print a preinclude warning
on both attempts. `DI` preserves both actual reports; the reader's
`current_records` excludes restarted and aborted attempts. Diagnostics after
parser teardown use module zero, empty source and parser context, no physical
point and no parameter frames. They do not inspect a retired lexer. Early
command-line failures before the diagnostic writer starts do not publish an
artifact.

The semantic model's `reported-diagnostic-counts` capability requires one
`K module <module-id> reported-diagnostic-counts` group per retained module.
Its six values are report count, error count, warning count, promoted warning
count, native error count and attempt outcome. This summary survives compact
output and rejected expression recovery, while discarded attempts still roll
back with their model buffers. The reader requires exact DI and context
coverage, native counter progression and summary agreement even when a
corruption repairs the transport footer totals. These counts describe
reported checks, not semantic validity of recovered expressions. The reader
requires a rejected retained attempt to have exactly one R marker. Accepted
attempts cannot carry one; restarted and aborted attempts cannot be retained
as model modules. A missing R cannot be hidden by replacing RECOVERY with a
recounted END footer.

The reader exposes `module_validity` and `expression_validity` using those
native outcomes, OWN associations and STE results. Expressions in an accepted
module are accepted observations. Every expression in a rejected module stays
provisional; a recovered, unmatched or unclosed owning statement marks it
`recovery-affected`. This includes typed constants constructed by parser
recovery for an invalid expression such as `1 +`. A physical coordinate is a
source observation and does not certify semantic validity. Surrounding parsed
statements remain distinguishable without certifying their dependencies on a
rejected module's symbols.

The independent writer rejects records above one MiB after escaping as well
as its existing total-byte bound. Copied parameter data is bounded by 4096
frames and one MiB of unescaped names. Count, allocation or publication failure
abandons staging and preserves the previous artifact. Older transports omit
both optional diagnostic families; they remain readable without claiming the
new context or attempt guarantees.

`-semantic-diagnostics <file>` publishes an independent invocation artifact.
The compiler reports its actual diagnostics through the same observer used
by the semantic model. A rejected module can complete this artifact without
publishing authoritative AST facts. Diagnostic output neither enables recovery
facts nor changes the compiler's exit status. The option can be used alongside
`-semantic-model`, with distinct output destinations.

The tab-separated format starts with `FBCDIA`, version `1`, and the compiler
version. Text fields use the semantic model's percent-escaped byte encoding.
Record tags remain literal ASCII. Record layouts are:

| Record | Fields after the tag |
| --- | --- |
| SRC | sequential source ID, source path |
| M | sequential module ID, root source path, target ID |
| CAP | module ID, or zero for an invocation capability, capability name, availability |
| DI | sequential diagnostic ID, module attempt ID or zero for an invocation diagnostic, severity, compiler code, parser context, source path, displayed line, message, detail, custom text, physical-point flag, physical line, zero-based physical column |
| DC | diagnostic ID, escaped reporter-policy field group |
| DP | diagnostic ID, frame ordinal, native token, parameter ordinal, provided spelling, procedure name, owner name, procedure kind |
| ME | module attempt ID, accepted/rejected/restarted/aborted outcome, native error count or -1 for an aborted attempt |
| END | format version, module count, source count, diagnostic count, error count, compilation-succeeded flag |

Sources retain observation order and unique path spelling. Every module root
and nonempty diagnostic source must have a source record. Source diagnostics
belong to the current attempt; invocation diagnostics use module zero.
Severity is `error` or `warning`; flags are `0` or `1`. A
complete artifact can end with compilation-succeeded `0`. Successful compilation
has no error diagnostics. A reader supplied the compiler exit code checks that
the outcome agrees. Readers reject incomplete records, invalid identities,
counts, escaped fields and inconsistent physical points before exposing facts.

Module capabilities use optional `CAP` records. The signature capability is
`procedure-signature-mismatches`, with availability `available`. A module can
advertise it once; its module ID must be the current module. Complete signature
classification requires coverage in every module. Older schema-1 artifacts
without this capability remain valid diagnostic transports. They cannot prove
the absence of signature conflicts. A `procedure-signature-mismatch` diagnostic
without its own module's capability is invalid.

The independent `variable-case-collisions` capability observes actual variable
rejections in the native duplicate checker. Each module advertises it once;
complete coverage requires all modules. A `variable-case-collision` DI kind
requires its own module's capability. Older artifacts without it remain valid
transports but do not establish the absence of these collisions.

The symbol allocator retains the raw spelling supplied to a live variable,
including variables lowered from procedure formals. The duplicate checker
selects the actual conflicting variable after applying scope and legacy suffix
rules. A different original spelling classifies that rejected binding only.
Accepted EXTERN reuse, REDIM, shadowing and suffix-distinct bindings remain
quiet. Constants, procedures, reserved symbols and fields do not supply this
variable proof. The parser scopes the kind around its actual redefinition
error and retains the current identifier point across continued declarations.
A written preceding token can anchor a generated name; wholly generated
declarations remain logical observations without editable coordinates.

The serial parser thread owns a hash index of live native identities. Each
payload owns its immutable borrowed hash key, spelling, canonical name and
symbol-table guard. Native removal unlinks the hash item before deleting the
payload; module and invocation completion release every remaining payload.
Temporary variables are excluded. Collection is bounded by 100,000 live
bindings, 64 MiB of retained name bytes and 20 million bucket comparisons per
module. Exhaustion prevents diagnostic publication and preserves the prior
destination. These observations leave duplicate acceptance and code emission
unchanged; the existing public duplicate-check signature is preserved.

Displayed lines can be affected by `#line`. Ordinary physical points use the
last consumed token only when its source and displayed line agree with the
reported diagnostic. A scoped declaration point instead retains the parsed
procedure name, including its original physical line in a continued header.
A written header-start token can anchor a generated name. Fully generated
headers remain logical observations when no physical token is available.
These are diagnostic points, not editable expression ranges. Missing physical
points have a zero flag, line and column; no range is reconstructed from text.

Parser contexts distinguish unknown LINE INPUT character-buffer capacity,
NEXT counter binding failures, NEXT variable mismatch and native procedure
signature conflicts. Consumers use these contexts rather than console text.
The signature classification covers rejected prototype additions and actual
prototype/body type, result, calling convention, parameter and BYREF-result
checks. Prototype comparison uses selected types and subtypes, formal modes,
descriptor ranks, result contracts, explicit aliases and optional defaults.
Legal overloads remain accepted. Exact duplicate declarations remain ordinary
redefinition diagnostics. Default-argument warnings are not error proofs.

Header parsing can repair an unknown type or malformed parameter. Such a
header cannot prove a signature conflict. The independent writer tracks native
identities of invalid retained procedure headers for the current module. A
valid newly allocated symbol at a reused address removes the obsolete entry.
The tracking array grows geometrically from 32 entries, is bounded by 100,000
identities and has a two-million-comparison work budget per module. Exhaustion
prevents publication of incomplete evidence. Module and invocation completion
release this state. This diagnostic observation does not change legacy repeated
prototype acceptance or any ordinary compiler check.

The writer bounds output to 64 MiB, 5,000 sources and 100,000 diagnostics. It
uses checked staging and protects source, backend and other semantic output
paths before publication. Invocation state is released on completion or
compiler restart. Both independent and native readers enforce those bounds;
the native reader grows retained diagnostics in blocks and uses a sorted
source index for repeated path lookups.

Compiler checks passed 75 cases across Win32, Win64 and Linux x64, including
six source encodings, valid and rejected modules, unchanged generated C,
coexisting sidecars and protected output collisions. Both readers agreed on
65 genuine, malformed and growth cases. Native linter selections passed
20 encoding, target, include and suppression cases.

### Original loop condition inputs

Full schema-27 models advertise `loop-condition-inputs`. Accepted WHILE and
DO/LOOP statements retain a paired property group on their owning procedure:

| Property | Value |
| --- | --- |
| `loop-condition-kind:<statement-id>` | `while`, `do`, `do-while`, `do-until`, `loop`, `loop-while`, or `loop-until` |
| `loop-condition-expression:<statement-id>` | original expression ID, or zero for bare DO/LOOP |

Conditional statements additionally retain `H symbol <procedure-id> expression
<expression-id> loop-condition <statement-id>`. The parser observes the accepted
predicate before branch construction can convert or fold it. Zero observations
for bare grammar distinguish unconditional statements from missing observations.
Readers require matching statement ownership, procedure and module closure,
complete property groups, condition markers and actual WHILE/DO construct links.
Compact models mark the capability unavailable and omit these observations.

Independent compiler checks passed 20 cases across Win32, Win64 and Linux x64
in six encodings, including macros, continuations and constant predicates.
Generated C remained byte-identical. The production native reader and independent
Python reader also rejected 18 malformed loop observation groups.

### Original IF and ELSEIF conditions

Full schema-27 models advertise `if-condition-inputs`. Every accepted IF or
ELSEIF header retains its original predicate before `astBuildBranch` can
convert it, invoke an overloaded conversion or fold the branch:

| Record | Value |
| --- | --- |
| `K symbol <procedure-id> if-condition-expression:<statement-id>` | Original predicate expression ID |
| `H symbol <procedure-id> expression <expression-id> if-condition <statement-id>` | Independent occurrence marker |

The statement's native opening token distinguishes IF from ELSEIF. Single-line,
nested and legacy GOTO forms use the same facts. Constant predicates keep their
original typed values even when the lowered branch no longer reads them.
Both readers require exact expression ownership, a parsed compound statement,
a procedure owner in the same module, and matching property and marker records.
Coverage includes every accepted IF and ELSEIF when the capability is available;
removing both records therefore cannot turn a missing predicate into valid data.
Compact models advertise unavailable coverage and omit these observations.

### Original and selected array subscripts

Full schema-27 models advertise `array-subscript-inputs`. Each accepted fixed
or dynamic array access retains these properties on its selected element E:

| Property | Value |
| --- | --- |
| `array-subscript-symbol` | resolved array variable or field symbol ID |
| `array-subscript-rank` | accepted rank, from one through eight |
| `array-subscript-index:<dimension>` | original input E before integer conversion |
| `array-subscript-selected-index:<dimension>` | converted integer input E before offset scaling |

Dimensions are zero based. A distinct selected-index E records the compiler's
integer conversion but has a nonphysical source range; consumers must use the
original index E for source queries. A no-op conversion can reuse the original E ID.
`H symbol <array-id> expression <element-id> array-subscript 0` closes the group.
Parser locations anchor both reads and assignment destinations independently of
expression frames. The observations precede descriptor indexing, multiplication
by element size and field selection; none must be recovered from byte offsets.

Readers require complete rank-sized groups, A/S rank agreement, selected element
type agreement, integer selected indices, statement and module closure, ordered
input IDs and one matching relation. Unknown descriptor bounds remain unknown.
Compact models mark the capability unavailable and omit the groups.

Compiler checks passed 20 cases across Win32, Win64 and Linux x64 in six source
encodings. Generated C remained byte-identical. Both readers rejected 26 malformed
groups with valid completion totals. Cases include array fields, macro accesses,
unknown-rank formals, nested indices, floating conversion and assignment targets.


The optional full-model `array-bound-query-inputs` capability retains native
LBOUND and UBOUND occurrences before fixed-array folding. Each query owns four
immutable `K expression` properties: `array-bound-kind` (`lower` or `upper`),
`array-bound-symbol`, `array-bound-dimension` and
`array-bound-selected-dimension`. `H symbol <array> expression <result>
array-bound-query 0` preserves occurrence membership independently of its value.
The original dimension is observed before the compiler converts it to INTEGER;
the selected dimension records that actual conversion. Their expression IDs
satisfy original <= selected < result and share accepted statement and module
ownership. An omitted dimension is the compiler's generated one. The result has
INTEGER type whether it is a constant or a runtime call. Array identity also
covers fields and descriptor formals; these facts do not claim allocation,
empty storage or execution. Compact exports mark the capability unavailable.
Both readers check group closure, marker membership and converted types.

Full exports with `array-storage-inputs` retain the storage selected before
array indexing and bound-query folding. Each result has three expression
properties: `array-storage-symbol`, `array-storage-kind` (`variable` or
`field`) and `array-storage-receiver`. Plain arrays use receiver zero; their
canonical symbol identifies the storage. Fields retain a positive native node
ID describing the original containing record address. The selected field alone
does not distinguish arrays belonging to two different objects.

`H symbol <array> expression <result> array-storage-selection 0` independently
records every group. Field inputs also have `H expression <result> node
<receiver> array-storage-input 0` and `H symbol <array> node <receiver>
array-storage-root 0`. A receiver root belongs to the array field and its
accepted statement. All descendants share that statement and module, and none
has an execution phase. These borrowed parser snapshots observe addresses;
they do not establish that a dereference or element access executes. Exporting
them neither clones nor retains compiler AST allocations.

Unindexed field prefixes keep the receiver ID in the module's expression
association chain until a bound query consumes the storage. The query and its
prefix can refer to the same snapshot. Both readers require exact agreement
between properties and independent relations, and complete storage coverage for
all subscript and bound groups when the capability is available. Unknown keys,
duplicate groups, missing roots, foreign ownership and phased snapshots are
rejected. Earlier producers remain readable without promising this capability.
Compact exports advertise it as unavailable and omit storage observations.

The optional full-model `procedure-exit-labels` capability exports
`H symbol <procedure> symbol <label> procedure-exit-label 0`. The label is
the procedure AST's actual shared exit target, including native cleanup paths.
It is not inferred from RETURN or EXIT spelling. Readers require a signature,
a label in the same module, unique membership and a CL receipt in the body's
phase. Compiler-generated module constructors may keep their label in the
module's symbol table; compiler origin and phase membership validate that case.
Compact exports mark this capability unavailable. It does not prove that an
exit executes, that OPEN succeeds or that a callee closes any resource.
Compiler checks passed eight cases on Win32 and Linux x64, with byte-identical
generated C. Both readers passed 439 schema cases, including nine exit-label
closure and compatibility cases.

The optional full-model `string-initializer-copy-contracts` capability adds
`K expression expression-ID string-initializer-copy kind` to each accepted
fixed-character initializer group. Actual TYPEINI runtime lowering and static
emission select `runtime-terminated`, `runtime-counted`, `runtime-wide`,
`static-bytes` or `static-wide`. Clones selecting different contracts remain
`ambiguous`; unused static storage and other unlowered initializers remain
`unselected`. The compiler owns one bounded byte per expression and retains no
AST pointers in this index. Binding-only and expression-only exports omit it.
Readers require complete copy coverage only when this capability is available;
legacy groups without the capability remain accepted. Unknown kinds and a copy
property under an unavailable capability are rejected.

Counted fixed String storage differs from zero-terminated character storage.
Static narrow literal emission preserves embedded zeros, while a runtime
literal input stops at its first zero. BOM-marked Unicode source selects wide
literals; narrow conversion of a static wide literal containing a zero needs a
separate payload proof. Eight compiler checks passed on Windows and Linux with
byte-identical generated C. Both readers passed 447 schema cases.

The optional full-model `sequence-tail-branch-contracts` capability adds
`K node root-ID sequence-tail-branch-node child-ID` and an actual
`CE conditional-label` edge for an operator at the final right-child tail of
an AST LINK sequence. Every LINK child on that path is evaluated unconditionally.
The target must be a root label in the same phase. A checked temporary bitmap
owns at most one MiB per phase and distinguishes internal IIF labels from CB
destinations. Internal expression flow, additional transfers and assembly stay
unknown. Binding-only and expression-only exports omit these node groups.
Readers require complete properties, evaluation receipts, phase membership and
the matching selected conditional edge when the capability is available.
Legacy models without this capability and its groups remain accepted.

This closes a CFG gap in string comparisons lowered through cleanup sequences.
All consumers see the actual edge; predecessor proofs cannot mistake its target
for a block with only one fallthrough predecessor. Eight compiler checks passed
with byte-identical generated C on Windows and Linux. Both readers passed 459
schema cases, including damaged groups and legacy capability handling.

## Original declaration typing inputs

Full models advertise `declaration-typing-inputs`. Variable declarations handled
by the DIM, STATIC, COMMON and EXTERN grammar, and CONST declarations, retain a
separate group for each accepted parser dispatch. REDIM operations, FOR counter
syntax, auto-typed VAR and ordinary instance fields are outside this group.
Each group uses the procedure identity, or the global namespace when there is
no procedure. Its opening allocates an opaque observation identity:

```
K symbol owner declaration-type-group:group statement-ID<TAB>kind
K symbol owner declaration-type-input:group:ordinal symbol-ID<TAB>written-type<TAB>initializer-kind<TAB>source-context-ID
K symbol owner declaration-type-end:group count
```

The payload tabs are escaped by the normal K wire encoding. Ordinals start at
one and completion covers every accepted symbol in the original list. A leading
AS clause belongs to every symbol in that list. Per-symbol AS clauses and active
identifier suffixes remain separate parser choices. Variable choices are `as`,
`suffix` and `implicit`; constant choices are `as`, `suffix` and `inferred`.
The choices are captured before default typing or initializer conversion changes
the selected data type. An ignored suffix in modern FB does not become a type.

Initializer kinds are zero for no explicit initializer, one for ANY, two for
an accepted value or aggregate initializer, and three for an actual scalar
constant whose selected value is zero, one or signed minus one (including
Boolean true). Unsigned maxima and all-ones pointer addresses are value inputs. The third kind requires
one TYPEINI assignment with the same full type and subtype as its root and no
array dimensions. This preserves the simple-value style exception using native
values, including folded constants and casts. A one-field record retains its
aggregate initializer semantics. The inspection neither changes nor owns ASTs.
CONST inputs always have initializer kind two.

An identifier's actual location is attached to its source context with the
input key as its LOC role. SRC preserves the include spelling; FILE supplies
the captured canonical path for reporting. Available expansion origins use MR
on the group owner with the same role. A macro's final replacement token can
lack an individual physical location or expansion identity. The accepted group
statement remains an honest reporting anchor; it does not supply an editable
identifier range.

Each original parser formal carrying `formal-span-kind` also retains
`K symbol original-parameter formal-written-type as|suffix|implicit|vararg`.
These identities precede prototype merging and callback interning. Canonical G
records alone cannot recover the original grammar choice. Varargs retain their
own kind; compiler-created receivers have no written-formal observation.

Readers require complete and unique groups, bounded canonical identities,
contiguous ordinals, same-module statements, symbols and source contexts, valid
classes and initializer choices, and full written-formal coverage. Compact
exports advertise this capability as unavailable and omit these observations.
Older models without the capability remain valid and do not establish a type
spelling policy. All observation state belongs to the existing parser thread;
no AST allocation, parser choice, emitted instruction or ABI is changed.

## Original procedure typing inputs

Full models advertise `procedure-typing-inputs`. Each accepted named prototype
or definition retains its original result-type grammar before canonical
procedure reuse. Definitions also retain the written visibility before
`OPTION PRIVATE`, `OPTION PUBLIC` or member defaults select the final scope:

```
K symbol selected-procedure procedure-typing-input:identity statement-ID<TAB>role<TAB>kind<TAB>result-form<TAB>exported
K symbol selected-procedure procedure-written-visibility:statement-ID default|public|private
```

The first key uses a unique detail identity. Its payload tabs use normal K
escaping. Roles are `prototype` and `definition`; kinds are `sub`, `function`,
`property`, `operator`, `constructor` and `destructor`. A SUB has result form
`none`; a FUNCTION retains `as`, `suffix` or `implicit`. Other procedure kinds
use `special`. The export flag is zero or one at that accepted occurrence.
An inactive identifier suffix in modern FB does not become a written type.

These observations belong to individual accepted headers. A typed prototype
and an implicit definition can share the same selected symbol while retaining
different forms. Completed T/F metadata supplies the selected type, kind and
actual lexical owner; it cannot reconstruct the original grammar. In the same
way, a final private T visibility does not prove that PRIVATE was written.
Anonymous callback signatures do not create named-header observations.

Readers require unique bounded identities, accepted same-module statements,
selected procedure symbols and kinds, and visibility for every definition.
Prototypes have no written-visibility record. Named DCL/OWN receipts and accepted
procedure statement routes establish complete coverage. Compact exports mark
the capability unavailable and omit both properties. Older models without
the capability remain valid but cannot establish these spelling policies.
The existing parser thread owns the observations; no AST ownership, language
choice, emitted instruction or ABI changes.

## Scalar dynamic String declarations

Full models advertise `scalar-string-declarations`. A `K symbol` property
`scalar-string-declaration` stores four tab-separated fields: accepted statement
ID, original initializer expression ID, grammar kind (`dim`, `static`, `field`),
and source-context ID. Expression zero denotes the compiler's default
initialization. Nonzero expressions retain their original `OWN` statement and
typed `E`/`C` values before descriptor assignment conversion or field-constructor
cloning. Calls retain their expression identity without a fabricated value.

Only scalar, non-reference, non-const dynamic String storage is covered. VAR
inference, arrays, fixed strings, character buffers and pointer storage have
different initialization contracts. DIM/STATIC facts agree with the original
declaration-typing group. User field facts agree with the accepted aggregate
body and are complete for `B declaration` field history. The parser records
default fields as well as explicitly initialized fields. Local STATIC String
storage currently rejects an explicit initializer; failed compilation never
publishes an accepted model.

The identifier location is a `LOC source-context` role named
`scalar-string-declaration:<symbol ID>`. An expanded identifier instead retains
its `MR symbol` origin under `scalar-string-declaration`. Bindings-only and
expressions-only models advertise unavailable coverage and omit these facts.

## Aggregate bodies and written access sections

Full models advertise `aggregate-access-sections`. The accepted TYPE/UNION
body retains its opening statement and the complete sequence of explicit
PUBLIC, PRIVATE and PROTECTED sections from the member grammar:

```
K symbol aggregate aggregate-body-statement opening-statement-ID
K symbol aggregate aggregate-access-section:ordinal section-statement-ID<TAB>public|private|protected
K symbol aggregate aggregate-access-count count
```

Ordinals start at one within each body; counts include zero for bodies without
explicit sections. The section payload uses normal K tab escaping. Named and
anonymous aggregates retain separate owners. A UNION has no accepted access
sections. The body's opening ST owns its TYPE/UNION BLK; each section ST belongs
to that same BLK and uses the accepted `aggregate-member` route. Completed T/U
metadata supplies the selected aggregate class and type/union layout.

These observations preserve source order after macro expansion and active
conditional selection. A nested body does not change its parent's current
visibility. Default public access remains implicit: the first written section
is a separate policy choice from a repeated explicit section. Readers require
unique body ownership, one completion count, contiguous unique ordinals and
complete section coverage. Reordering K facts cannot change their logical order.

Compact exports advertise the capability as unavailable and omit these
properties. Older models without the capability remain valid but do not prove
an access-section policy. The existing parser thread owns the sequence counter;
the observations add no AST ownership, grammar choice, emitted code or ABI change.

## Accepted declaration repetitions

Full models advertise `declaration-repetition-inputs`. Each accepted EXTERN
variable, TYPE alias and named prototype has an occurrence-specific property:

```
K symbol selected-symbol-ID redeclaration-input:occurrence-ID statement-ID<TAB>extern|typedef|prototype<TAB>repeated<TAB>source-context-ID
```

The four payload fields use ordinary K percent escaping. The occurrence ID is
bounded by the detail stream and must be unique. The repetition flag is zero
or one. Owner classes are variable (1), typedef (13) and procedure (3),
respectively. Each occurrence belongs to an accepted statement in its source
context and module. This records the parser's decision before the earlier
declaration state is refined or an unused prototype header is discarded.

An EXTERN repetition has compatible selected types and exactly the earlier
array rank and fixed bounds. An unknown rank becoming known is a refinement,
even though both declarations resolve to the same final symbol. Aliases also
compare their selected storage extent and fixed-character flag. Accepted
legacy prototype repetitions use the compiler's existing result, convention,
formal mode/rank and optional-default matching. Discarded procedure and formal
symbols retain canonical relationships to the selected prototype; their
original DCL names remain observations of their own declarations.

Physical identifier sites use `LOC source-context` with the occurrence's
property key. Generated names use a distinct `MR symbol` origin under that
same key. The `redeclaration-` prefix avoids the macro recorder's deliberate
deduplication of ordinary `declaration-` symbol origins. Generated aliases can
lack an editable B range: their native declaration origin and occurrence
origin instead identify the accepted macro statement and real invocation.

Readers require complete EXTERN group and named prototype coverage, all
physical alias declarations, and generated alias declaration origins. A
repetition must have an earlier declaration of the same selected symbol.
Binding and expression exports advertise unavailable coverage and omit these
properties. Older models remain valid but do not prove declaration repetition.
The observations do not change accepted syntax, emitted code or ABI selection.

## Original callback convention inputs

Full schema-27 models advertise `procedure-callback-inputs`. Native parsing
records each anonymous FUNCTION/SUB type occurrence after selecting its
procedure-pointer symbol, including occurrences sharing one interned type:

```
K symbol selected-callback-ID callback-convention-input:identity statement-ID<TAB>explicit<TAB>source-context-ID
K symbol selected-procedure-ID procedure-abi-input:identity statement-ID<TAB>prototype|definition<TAB>LIB<TAB>ALIAS<TAB>source-context-ID<TAB>callback-count
```

Payload tabs use ordinary K percent escaping. Flags are zero or one. The
explicit flag records the active native calling-convention choice. In
particular, `-z no-fastcall` and `-z no-thiscall` can disable a written choice.
It does not describe the containing procedure's convention. Callback counts
include anonymous types parsed in that original header before canonical
procedure reuse; definitions have a zero LIB flag. Named type aliases parsed
in earlier statements retain their own occurrences.

The callback site is the consumed FUNCTION/SUB keyword. LOC identifies a
physical or remapped source point; generated tokens instead retain an MR
origin at the actual macro invocation. Procedure ABI sites use the original
procedure name. Readers require unique bounded occurrence IDs, selected
procedure-pointer owners, same-module accepted statement/source ownership,
and complete ABI receipts matching procedure-typing-inputs and callback counts.
Property order does not determine ownership or occurrence identity.

Named header receipts require a parsed statement ending. An indirect SUB cast
can consume and publish a void call while the statement dispatcher retains
its unmatched route. Callback type receipts on that route require a typed
indirect void-call AST in the same statement and a reachable selected callback
signature. This includes nested callback formal/result types. An unused receipt,
a different signature, or an unmatched named header cannot use this exception.

Compact models mark this capability unavailable and omit these properties.
Older full models remain valid but cannot establish callback explicitness.
The existing parser thread owns the module counter, reset at module start
and bounded by the 83886080-detail limit. These facts retain no native symbol
pointers or AST ownership and do not change calling-convention selection.

## Ordered aggregate source fields

Full models advertise `aggregate-field-order`. Every finalized aggregate with
`declared-field-count` also retains a complete one-based native member list:

```
K symbol aggregate-ID declared-field:ordinal field-ID
```

The list walks the accepted native member table, preserving positional field
order explicitly. Symbol identity allocation and byte offsets do not define
this order. It includes promoted anonymous source fields and excludes hidden
base storage, dynamic descriptors, Static variables and procedures, as does
the existing source-field count. Zero fields produce a count and no entries.
Only finalized snapshots establish completeness. Observations borrow the
native table during serialization; no symbol pointer survives the walk.

Both readers require complete bounded ordinals, unique source fields, final
layout, exact member counts and matching native owners and modules. Compact
modes advertise unavailable coverage and omit the list. Older models without
the capability remain valid; their field counts alone do not prove order.

FBL-DECL-024 consumes this list, declaration-typing groups, source routine
ownership and ordinary constant assignment receipts in the pre-load AST.
It reviews a single uninitialized DIM followed by one assignment per field
in the same parser parent, compound and procedure. Blank lines, comments,
inactive code, continuations and colon separators do not invent statements.
Labels, calls, declarations and control boundaries interrupt the sequence.
Aliases, namespaces and macro expansions keep their actual native identities.

The existing plain-integer-record policy excludes constructors, destructors,
methods, Static/nested members, default field initializers, arrays, bit fields,
unions, inheritance, overlap and non-integer field storage. RHS values must be
original compiler-valued constants; variable reads, calls and op= updates do
not establish this recommendation. Compiler-generated module procedures do
not turn module-level DIM into a user routine local. Findings are collected
before bounded publication, with declaration LOC or macro origin sites.
Style defaults and explicit selection retain the original activation policy.

## Native procedure object symbol observations

Full models advertise `procedure-object-symbol-observations`. Source procedure
snapshots, excluding procedure-pointer signatures, carry the optional properties
`procedure-object-symbol-state` and `procedure-object-symbol`. GAS/GAS64 report
`observed` with the exact cached object symbol, or `unobserved` with an empty name.
The exporter reads the name already selected by native emission. It does not call
the mangler, allocate identifiers, or retain a symbol pointer beyond its lifetime.
Consumers use the final snapshot for each symbol ID.

C and LLVM currently report `unsupported-backend` with an empty object name.
Their compiler identifiers can differ from the actual object symbols because of
assembler aliases, target decoration, or LLVM quoting. Compact models omit these
properties and advertise unavailable coverage. Older models remain readable;
missing properties mean unknown.

An observed object name identifies a procedure for later linker observations.
It does not prove a reference, an undefined symbol, a missing implementation,
or the absence of an implementation in another object or library. Actual link
resolution requires the complete native link inputs and linker decisions.

## Independent native link diagnostics

`-semantic-link-diagnostics <file>` requests a separate `FBCLNK` schema-2
artifact. It works without `-semantic-model`; a rejected compilation or failed
link does not make a recovered AST acceptable. Completion describes the native
invocation outcome, including an unattempted link under `-r` or `-c`.

Records are ASCII TSV with the same uppercase percent byte escapes as FBCSEM.
The header is `FBCLNK, 2, producer-version`. Readers also accept schema 1,
which has no native-access flag and cannot establish a declaration reference.
The remaining schema-2 record fields are:

| Record | Fields after the tag |
| --- | --- |
| `M` | module ID, source path, native target ID, backend enum |
| `FILE` | revision ID, module ID, opened source path, lowercase SHA-256, byte length |
| `SRE` | revision ID, `verified` |
| `P` | procedure ID, module ID, kind, first accepted header role, spelling, object-name state, object name, opened source path, physical-point flag, raw line, raw column, native-access flag |
| `ARGS` | native link arguments before adding the observation helper or generating a response file |
| `U` | callback ID, native failure kind, exact callback symbol/library argument |
| `TOTAL` | module count, source revision count, procedure count |
| `LINK` | attempted flag, completed flag, native tool exit, callback coverage, tool path |
| `END` | schema version, callback count, whole-invocation success flag |

Modules, source revisions and callbacks have serial IDs. Procedure IDs are
allocated at accepted native headers and emitted on native symbol release;
release order can differ from allocation order. Repeated includes retain
distinct revisions. Source hashes are observed and verified through FBC's
already-open source streams. `#line` never replaces that opened-file owner.
Generated headers and all remaps have no physical-point claim. Physical lines
are one-based and raw lexer columns are zero-based.

GAS/GAS64 copy only an already selected cached procedure object name, with
`observed` or `unobserved` state. C/GCC and C/Clang record the selected assembler
alias or target ABI name at native header emission. LLVM records the selected
global identifier after native quoting and target-prefix handling. These
observations do not change code emission or allocate extra native identifiers.
Procedure-pointer signatures are excluded. A prototype followed by a definition
retains its first accepted header role. A failed compilation can snapshot live
registrations before ordinary parser teardown, without using a recovered AST.
The native-access flag copies the procedure's ACCESSED state before release.
Calls and procedure addresses set that state on the selected symbol. An emitted
prototype alone does not establish a reference, even when another declaration
shares the same ALIAS. The flag can include uses later removed by optimization;
an unresolved finding still requires the actual native linker callback.

GNU ld's `--error-handling-script` interface supplies `undefined-symbol` and
`missing-lib` observations directly. FBC discovers interface availability from
native tool help and calls the same compiler executable as a private helper.
The helper runs before compiler initialization only with the exact callback
arguments and an invocation-owned environment capsule. It appends to an existing
private journal after checking the native open-file identity and journal header.
It never creates or truncates a public destination. FBC restores the preceding
environment after the link and validates the completed journal before publishing.

An existing caller-supplied error helper is preserved and makes callback
coverage `unavailable`. Unsupported tools also retain their ordinary behavior.
A native link failure without classified callbacks remains an unknown failure;
it does not prove that no unresolved symbols exist. An unused prototype is not
an unresolved import, and separate objects or archives may resolve declarations
without a source `LIB` or `ALIAS` clause. Consumers must use the complete native
link inputs and match callbacks to observed object names before claiming a
source declaration is unresolved.

The checked writer protects inputs, includes, emissions, program outputs and
other semantic artifacts. Publication is atomic, and private staging is removed
on success or failure. Limits are 64 MiB per artifact, 16 MiB per callback journal,
5000 source revisions, 100000 procedure/module/callback records and 4096 native
bytes per symbol. Collection and hash lookup also have explicit memory/work
bounds. Readers require source closure, complete totals, supported record
shapes, native exit agreement and a final completion marker before retaining
usable facts. Consumers must verify observed source revisions are still current.

FBL-DECL-013 consumes this independent artifact when fblint is given
`--compiler-link`. Repeatable `--compiler-object`, `--compiler-library` and
`--compiler-library-path` options supply the project's actual native link
inputs and also enable this mode. `--compiler-prefix` selects a native SDK
when the semantic compiler is staged separately from its toolchain. Existing
target, backend, include, define and multithread options apply to both passes.
The linter builds an owned temporary program and never executes that program.

The rule requires a used native prototype, an observed object name, an exact
`undefined-symbol` callback and accepted native source ownership. It verifies raw
source hashes, including BOM bytes, against disk and the scan's source cache
before publishing findings. Unused prototypes, resolved separate objects and
archives do not produce this finding. Missing link inputs, unavailable callback
coverage on failure, old providers and rejected source are analysis failures
when native linking is requested. Remapped/generated declarations without a
physical point use an unlocated finding at line and column zero.

Explicit selection without a link context reports the missing context instead
of recovering the former EXTERN/LIB/ALIAS source heuristic. Ordinary scans
without native link mode do not claim that declaration resolution was checked.

## Original constant and bound call inputs

Full models advertise `parsed-constant-symbols`, `bound-expression-symbols`
and `source-call-bindings`. Compact models mark these capabilities unavailable.
The optional schema-27 properties are:

| Record | Meaning |
| --- | --- |
| `K expression <E> constant-symbol <S>` | Selected CONST symbol at the original constant atom parser |
| `K expression <E> constant-atom-kind boolean-literal` | FBC's predefined Boolean literal symbol |
| `K expression <E> constant-atom-kind named-constant` | A source named constant, including a named string constant |
| `K expression <E> bound-value-symbol <S>` | Original scalar variable or field identity, including an implicit BYREF dereference |
| `H node <CALL> binding <B> source-binding 0` | The selected written callee occurrence before argument parsing |

Constant symbol and kind form a pair. The CONST symbol and original expression
belong to the same module. A Boolean literal has FBC's Boolean type and LITERAL
attribute, independently of its value. A named Boolean constant equal to True
does not acquire literal identity. String literal backing VAR storage does not
establish a bound variable name. Whole arrays, computed indices and explicit
pointer dereferences are excluded from the simple bound-value receipt.

These receipts describe original parser inputs, rather than every result later
associated with the same AST allocation. Consumers follow recorded
`parsed-expression-source` predecessors and inspect original `EX` operations
before accepting an atom. Grouping preserves identity; casts and folded
arithmetic or Boolean operations retain distinct operations. FBC also parses
a sole parenthesized SUB argument as a grouped expression.

Written direct CALL nodes use their native procedure symbol. A virtual CALL's
native symbol is an anonymous function-pointer signature; its `static-target`
relation owns the selected source procedure and interface. Source call bindings
must agree with that interface, rather than the function-pointer signature.
Macro calls can retain actual selected interfaces without a written callee
binding. Their statement ownership and macro invocation records provide native
reporting anchors. Indirect calls do not gain a fabricated written procedure.

Selected ARG nodes already name actual formal slots and retain original
`call-argument-expression` receipts. Their ABI chain can run in reverse source
order. Consumers map arguments by selected formal identity and ordinal, keeping
implicit receivers, variadic tails and omitted defaults distinct. These facts
do not establish call effects or require a change to emitted program code.

## Original enum declarations and members

Full models advertise `enum-declaration-inputs`. Bindings-only and
expressions-only models mark it unavailable and omit these properties:

| Record | Tab-separated property payload |
| --- | --- |
| `K symbol <enum S> enum-declaration-input` | Header statement identity, completed native member count |
| `K symbol <member S> enum-element-input` | Enum symbol identity, one-based member ordinal, member statement identity, explicit-initializer flag, original initializer expression identity |

The payload tabs use the ordinary `%09` field escaping. An implicit member
has flag zero and initializer identity zero. An explicit member has flag one
and the original constant expression identity observed before
`astConstFlushToInt()` consumes its AST. The selected member value remains
available in the member's ordinary `C symbol` record. The original expression
and the selected enum storage value serve different purposes.

These receipts describe the members accepted by `cEnumBody()`, including
anonymous declarations, comma-separated members, included declarations and
expanded macros. A CONST alias with the same enum subtype is not a member.
Non-Explicit enums inside Extern blocks place members in the surrounding
namespace, so a member's native namespace owner need not equal its enum.
The receipt supplies the actual enum independently of namespace placement.

Each declaration's native `U` element count closes its group. Ordinals must
cover that count exactly once, and every member subtype must match its enum.
The header has a native `BLK` enum construct and a parsed declaration or
aggregate-member route. Its first statement token can be PUBLIC or PRIVATE,
so that token alone does not establish the declaration kind. A member uses a
parsed enumerator statement whose parent and construct match that header.
Explicit initializer expressions use the native CONST
node class (16), have a compiler-valued constant, belong to the same module
and retain ownership by the member statement.

Both readers reject missing groups, repeated ordinals, inconsistent counts,
invalid initializer presence, foreign modules and conflicting receipts.
Counts are bounded before allocating ordinal tables. Receipt capture retains
identities in the existing export buffer; it introduces no AST ownership,
symbol-layout change or alteration to accepted grammar or generated code.

## Original IIf operands

Full models advertise `original-iif-inputs`. Bindings-only and expressions-only
models mark it unavailable and omit the following occurrence records:

| Record | Meaning |
| --- | --- |
| `K expression <result E> original-iif-inputs` | Original condition, true-arm and false-arm expression identities, in that order |
| `H symbol <module namespace S> expression <result E> parsed-iif 0` | Independent marker for the completed builtin IIf occurrence |

The property payload contains three decimal identities separated by escaped
`%09` tabs. The parser records the accepted operands before `astNewIIF()` can
convert the condition, lower the branches or discard an unselected constant
arm. Both original arms therefore remain available when the completed result
is a constant. The result receives a distinct expression occurrence even if
folding reuses the selected arm's AST allocation. Its ordinary `NT` and `C`
receipts describe the selected result, rather than the original input type.

Operand identities increase in parse order and precede the result identity.
All four expressions belong to the same parsed statement and module. The
namespace marker belongs to that module. Both readers require exactly one
property and one marker per occurrence, rejecting missing halves, duplicates,
invalid order and foreign statement or module references.

Later expression observations can link to the completed occurrence through
`parsed-expression-source`. A consumer following grouping or cast operands
stops at the original IIf occurrence before following the folded result into
its selected arm. Actual operators and ordinary selected calls remain distinct.
An ordinary function named IIf after `OPTION NOKEYWORD` receives no intrinsic
receipt. Macro and included occurrences retain their native statement and
module ownership; reporting coordinates have a separate role from operand
identity. These records add no AST ownership and do not change accepted source
or emitted program code.

## Original array initializer inputs

Full models advertise `original-array-initializer-inputs`. An accepted array
element retains these expression properties before assignment conversion or
implicit constructor lowering consumes its original input:

| Property | Value |
| --- | --- |
| `array-initializer-symbol` | source array variable or array field symbol ID |
| `array-initializer-dimension` | one-based innermost array dimension |
| `array-initializer-kind` | `assignment` or `constructor` |

The expression's native type remains its original input type. The source array
and its A records supply the selected destination and rank. Grouping remains an
ordinary original EX `group`, including its outer source range. Scalar fields in
an initialized array of records do not acquire an array role; only their actual
array fields qualify. Optional defaults, scalar constructor inputs and generated
padding have no element association. Compact models mark this capability
unavailable and omit the groups.

Readers require complete groups, source symbol origin, accepted statement and
module ownership, a valid array rank and an available capability. The compiler
records immutable identities rather than retaining initializer AST pointers.
The sidecar tests cover 18 original inputs and reject invalid groups across
GAS64, GAS and GCC, with unchanged emitted code and compiler diagnostics.

## Original ABI header policy inputs

Full models advertise `procedure-abi-policy-inputs available`. Each accepted
named SUB, FUNCTION or PROPERTY header retains its parser choices before
prototype merging, alongside its `procedure-abi-input:identity` receipt:

    K symbol procedure-ID abi-policy-input:identity written-convention<TAB>managed-string
    H symbol procedure-ID symbol procedure-ID abi-policy-input:identity statement-ID

Both values are canonical Boolean flags. Written convention means the parser
accepted CDECL, STDCALL, PASCAL, THISCALL or FASTCALL in this occurrence, even
if a target option ignores that convention. Managed string means the original
result or parameter type has FreeBASIC STRING as its base type, including
aliases and pointers. Final ABI modes and canonical merged signatures cannot
recover these occurrence choices.

Readers require one policy and one matching marker for every ABI header in
an available module, with the same procedure, occurrence identity and statement.
Compact exports mark this capability unavailable and omit these properties.
Older producers remain valid but do not prove these policies.

## Accepted source header policies

Full models advertise `source-header-policy-inputs available`. Each opened
source occurrence retains one property on its module's global namespace:

    K symbol namespace-ID header-policy:source-ID pragma-once<TAB>library-count<TAB>import-count

The first field records an accepted `#PRAGMA ONCE`; the counts cover accepted
`#INCLIB`/`#LIBPATH` inputs and USING statements that imported a namespace.
Counts belong to a source occurrence, so repeated includes and preincludes
remain distinct. Skipped or inactive directives do not add accepted inputs.
Namespace imports also retain the `namespace-import` statement operation.

Full models also advertise `namespace-import-recipient-inputs available`.
Each accepted USING statement retains its actual recipient namespace:

    K symbol namespace-ID header-import:statement-ID source-ID<TAB>recipient-namespace-ID

The property owner is the module's global namespace. The recipient is the
namespace passed to the symbol import operation. A USING inside a procedure
can still import into the global namespace; procedure ownership alone does
not prove that its imported names stay local. A named namespace recipient
contains the import within that namespace.

Each accepted library directive has a separate property on the same owner:

    K symbol namespace-ID header-library:identity source-ID<TAB>kind<TAB>escaped-value<TAB>conditional-branch-ID

`kind` is `inclib` or `libpath`. The value is escaped before the complete
payload is escaped, preserving literal tabs and percent characters. Physical
coordinates attach to the source occurrence, while macro origins attach to
the property's namespace owner. Generated tokens do not acquire editable
source ranges.

Readers require same-module namespace ownership, complete occurrence receipts,
canonical Boolean/count fields, matching counts, and valid conditional branches.
The recipient capability additionally requires one import receipt per accepted
operation, with same-source statement and recipient ownership. Earlier producers
can retain operation counts without recipient facts and remain readable. Compact
models mark both capabilities unavailable and omit these properties.

## Original namespace declaration inputs

Full models advertise `namespace-declaration-inputs available`. Each parser
namespace construct retains its accepted statement, selected namespace symbol
and canonical Boolean anonymous flag:

    K symbol owner-ID namespace-declaration:construct-ID statement-ID<TAB>namespace-ID<TAB>anonymous

The parser's grammar branch determines anonymity. Compiler-generated names or
missing physical bindings cannot distinguish an anonymous namespace from a
named namespace whose name came from a macro. Qualified openings retain each
nested namespace construct; reopened namespaces retain their separate openings.

Readers require complete namespace-construct coverage, canonical identities,
matching statement and construct ownership, and same-module namespace symbols.
Compact models mark the capability unavailable and omit these properties.
Older models remain readable without claiming these parser observations.

### Original function result inputs

Full models advertise `function-result-inputs`. The accepted result grammar
retains each input before result conversion, implicit BYREF address handling
or return-object construction consumes its original AST:

    K symbol routine-ID function-result-input:statement-ID style<TAB>reference-form<TAB>expression-ID<TAB>variable-ID
    K symbol routine-ID function-result-input-count count

The nested payload uses the ordinary outer field escaping. Style is `return`
or `assignment`. Reference form is `value`, implicit `reference`, or explicit
BYVAL `pointer`. Expression zero explicitly means no retained expression
identity; variable zero means the input is not a selected direct variable.
Implicit dereferences of BYREF parameters retain their declared variable.
Written pointer dereferences do not become parameter bindings.

Accepted inputs also emit `function-result-return` or
`function-result-assignment` statement operations. Readers require one input
per matching operation, an accepted statement owned by the routine, compatible
BYREF form, same-module referenced facts, and an exact count for every observed
procedure body. Compact models advertise this capability as unavailable.

### Explicit routine exit inputs

Full models advertise `procedure-exit-inputs`. After accepting an EXIT whose
actual target is the current routine's exit label, the grammar emits:

    K symbol routine-ID procedure-exit-input:statement-ID exit-label-ID
    K symbol routine-ID procedure-exit-input-count count
    SOP statement-ID procedure-explicit-exit

EXIT FOR/DO/WHILE/SELECT, RETURN and GOTO have distinct accepted routes and do
not produce this input. Readers match the target with `procedure-exit-label`,
close statement-operation coverage and require each observed body's exact
count. Source order and resolved label declarations can then support cleanup
policies without recognizing exit keywords or label spelling in source text.
Compact models mark this capability unavailable and omit the inputs.

### Accepted OPTION routes

Full models advertise `option-declaration-routes`. Each accepted OPTION adds
`OPT context-ID language-default option-route-statement-ID route-code` beside
its existing `option-statement` receipt. Codes are 1 BYVAL, 2 DYNAMIC, 3 STATIC,
4 GOSUB, 5 EXPLICIT, 6 PRIVATE, 7 ESCAPE, 8 BASE, 9 NOKEYWORD and 10 NOGOSUB.
The context contains the committed defaults. Repeated directives remain
separate occurrences even when the effective state is unchanged. Readers
require one route for each accepted OPTION statement, same-module context
ownership and agreement with the existing BASE/non-BASE receipt. Compact
models omit these receipts and mark this capability unavailable.

### Original array dimensions and string tokens

Full models advertise `array-dimension-inputs` and `string-literal-inputs`.
The array grammar records each dimension before default insertion and bound
lowering. Its input has the form:

    K symbol owner-ID array-dimension-input:statement-ID:ordinal dimension-index<TAB>route<TAB>upper-expression-ID<TAB>default-base
    K symbol owner-ID array-dimension-count:statement-ID count

Dimension indices are zero based. Routes are `implicit`, `explicit` and
`placeholder`; placeholders represent ANY and have no upper expression.
An ellipsis upper bound also has expression ID zero. The committed default
base agrees with the statement's entry context. Each directly parsed string
token is observed before adjacent token folding:

    K symbol owner-ID string-literal-input:statement-ID:ordinal expression-ID<TAB>form<TAB>has-backslash<TAB>escape-default
    K symbol owner-ID string-literal-count:statement-ID count

Forms are `plain`, `escaped` and `noescape`. The latter retains the explicit
`$` prefix's decision. Flags are 0 or 1. The expression references the
literal symbol and its complete decoded C value, including embedded zeros.
Named constant uses do not produce directly parsed token inputs. Counts are
emitted for every statement, including zero. Readers require consecutive
statement-local ordinals, matching owners and contexts, typed expressions,
and exact counts. Compact modes omit inputs and counts and mark both
capabilities unavailable.

Expressions-only output still retains the compiler-typed `E` range for each
accepted non-placeholder upper-bound expression. This preserves editor type
queries for complete dimension spellings such as `0 To 1` without advertising
the full-model declaration-input receipts.

Full models with `string-literal-lexemes` additionally emit exactly one
observation for each individual string input:

    K expression expression-ID string-literal-lexeme unit-kind<TAB>unit-count<TAB>hex-units<TAB>completeness

The unit kind is `bytes` (two uppercase hexadecimal digits per unit) or
`wide-units` (eight digits per host lexer unit). Counts are bounded by
`FB_MAXLITLEN`, currently 1024. These are the accepted lexer contents before
escape conversion, not the decoded C value and not raw source text. Prefixes
and delimiters are absent; the lexer has already collapsed doubled quotes.
Backslash spelling is retained, including that of macro-expanded tokens.
The existing input form and statement OPT context supply the effective mode;
MR and LOC supply physical token or macro invocation ownership.

Completeness is `complete` or `truncated`. The original scanner can accept a
long token with a warning while discarding its tail. Its has-backslash flag
covers even discarded units, so a truncated prefix need not contain that
backslash. This state does not invalidate the model or change compilation.
Spelling consumers must refuse incomplete content when their proposition
requires the entire literal. All observations and this capability are absent
or unavailable in compact modes. Preprocessor raw strings and QB raw DATA
are not ordinary parser string inputs; named constant uses are not new tokens.

## Selected member reference roles

Full models with macro provenance advertise `selected-member-roles=available`.
Binding-only, expression-only and macro-compact modes advertise it as
unavailable and omit these observations. An older producer without the
capability makes no coverage claim.

The selected FIELD symbol owns each immutable K observation:

| Property | Payload |
| --- | --- |
| `selected-member-binding-<B ordinal>` | role, receiver S identity |
| `selected-member-reference-<reference identity>` | role, receiver S identity, MI invocation identity |
| `selected-member-count:<module identity>` on the module global namespace | total observed FIELD references, including zero |

Payload components are separated by escaped tabs within the single K value.
The binding form identifies the exact existing B reference. The macro form
identifies the exact existing `MR symbol <FIELD> <MI> reference-<identity>`
record when the lexer cannot supply a real binding extent. Neither form
creates an editable source location or replaces existing LOC/MR provenance.

`expression` identifies the object member grammar and `type` identifies the
type-member grammar used by queries such as `SizeOf(Overlay.member)`.
Their receiver is the actual aggregate used for member lookup, which need
not equal the field's declaring owner in anonymous or inherited aggregates.
`symbol` identifies a resolved field reference outside those grammars, such
as an assembler field offset, and has receiver zero. These roles do not claim
that a read executes, that a union field is active, or that storage is valid.
Unevaluated object expressions retain role `expression`.

Each selection is observed before member-chain lowering. Intermediate members
remain distinct even when only the final field survives in the AST. Repeated
uses of one field inside a macro retain separate reference observations,
including when one use is a type query and another is an object expression.
FreeBASIC's builtin OffsetOf expands a macro expression; its selected fields
therefore have expression role. A policy needing that distinction can join
the existing selected macro definition and symbol origin. A source macro with
the same name has a separate definition identity and source origin.

Readers verify same-module FIELD/aggregate identities, exact B/MR associations,
canonical bounded identities, immutable observations and the independent
module count. Every retained FIELD reference must have an observation when
the capability is available. Missing metadata is not an implicit expression
role. The compiler fails the transaction at its member-count limit; the
observation retains no AST pointers and does not change program emission.

## Native sequential reader interfaces

The shared `inc/fbc-semantic-binary.bi` codec provides two sequential binary
interfaces. `FbcSemNext` returns a reconstructed TSV record for existing text
consumers. `FbcSemNextFields` fills a caller-owned, zero-based String array and
returns its field count, including the record tag. Zero indicates EOF or
failure; `reader.failure` distinguishes them. The logical header has three
fields. Both interfaces retain the same raw record offsets and lengths for
subsequent indexed reads.

The field interface preserves encoded schema-27 wire spelling. It does not
percent-decode values or validate semantic relationships. Consumers must check
the record's expected arity and encoded-field rules before decoding and
publishing a row. A failed read may leave partial array values, which are not
an accepted record. Insufficient capacity and a nonzero array lower bound are
refused. Each field owns its string storage; no value borrows the reader buffer.

Framing, dictionary definitions, token bounds and expanded record-size limits
are shared by the two interfaces. This API adds no transport version, record
kind, capability or producer behavior. It permits indexed consumers to avoid
constructing and splitting an intermediate TSV line for every binary record.
Text exports continue through the existing text reader.

## Accepted primitive type inputs

Full models advertise `accepted-primitive-type-inputs` as available, including
macro-compact models. Binding-only and expression-only modes omit the family.
The global namespace owns a closed set of observations:

    K symbol namespace-ID primitive-type-input:detail-ID statement%09source-context%09keyword-token%09dtype%09ordinal
    LOC source-context source-context primitive-type-input:detail-ID ...
    K symbol namespace-ID accepted-primitive-type-count:module-ID count

Ordinals start at one within each module; the count includes an empty set.
The keyword token and dtype are compiler values, not a public type-name enum.
Consumers may classify the occurrence as an accepted primitive without decoding
those values. Aliases with the same final dtype use their symbol bindings and
do not acquire a primitive receipt. Preprocessor probes are not program type
occurrences.

LOC status independently controls physical projection. The lexer can also have
no source extent for a replacement token; that occurrence has no LOC. Full macro
provenance retains its MR origin under the same role. Compact macro mode still
counts the accepted type, without claiming that additional origin coverage.
Absent or unverified locations do not grant an editable keyword range. Readers
validate namespace/module ownership, statement and source identities,
ordinal/count closure and matching LOC/MR roles.

## Accepted primitive type layouts

Full models advertise `accepted-primitive-type-layouts`, including macro-compact
models. Each accepted primitive input has one optional-family companion with
the same detail identity and namespace owner:

    K symbol namespace-ID primitive-type-layout:detail-ID name%09storage-kind%09storage-bytes%09pointer-depth

`name` is the compiler's canonical type spelling, including accepted qualifiers,
pointer levels and fixed string length. Storage kinds are `value`, `pointer`,
`string-descriptor` and `unsized`. Byte widths are canonical unsigned decimal
strings; unsized types report zero. Pointer depth is a nonnegative integer.
Readers require one layout per input when this capability is available and
reject orphan, duplicate or mismatched companions. Older models without the
capability retain their existing primitive input contract.

The width belongs to the accepted type component, not an enclosing array or an
ABI argument slot. Pointer widths do not describe pointee storage. STRING and
USTRING descriptors do not include separately allocated character data. Fixed
Z/W/STRING types retain their complete accepted width, not just a character's
width. These public facts avoid requiring editor consumers to decode dtype
bit fields. They do not change parsing, symbol selection or emitted code.

## Selected typedefs, string indices and member receivers

Full models advertise `selected-type-alias-inputs` and
`string-subscript-inputs`. These observations retain accepted parser choices
before native lowering removes their spelling or operand shape. They do not
classify a typedef as numeric, textual, mutable or safe for a particular API.

The declaration parser snapshots the typedef selected by `cSymbolType` before
parsing a nested initializer or default. Its result slot belongs to the existing
single-threaded parser; consumers retain immutable symbol/expression IDs instead
of borrowing that slot or holding AST pointers. Each selection has a
`type-alias-input:<ordinal>` property on its symbol or explicit cast expression,
plus an independent `H` edge named `type-alias-input` to the typedef symbol.
Ordinals are consecutive within each module. A `type-alias-count:<module>`
property closes the stream, including modules with no selected aliases.

`type-alias-declaration-sites` additionally requires full macro provenance.
Eligible value declarations have a `type-alias-declaration-site:<ordinal>`
property with three tab-separated fields: source kind, occurrence identity and
native array rank. The kind identifies a declaration binding, formal occurrence,
formal source context or macro declaration. Bindings are cached per native
symbol, so a repeated EXTERN declaration or nested parse cannot borrow an
unrelated last occurrence. Unnamed formals retain their actual first token.

String subscripts retain `string-index-operand` and `string-index-index`
properties on the result expression. The `string-index-input` edge independently
joins the original string operand and original index. `string-index-count:<module>`
closes this stream. Dynamic strings, fixed strings, UString, ZString and WString
use the original index before conversion, address construction or UTF lowering.

`member-receiver-inputs` describes accepted field prefixes with an active source
expression range. Its `member-receiver-input` property contains four tab-separated
fields: receiver datatype, actual receiver type ID, selected field ID and owning
statement ID, or zero when preprocessing has no language statement. The datatype passes through the selected native/stable semantic
ABI, just like E/T facts. A `member-receiver-type` edge independently joins the
expression to its receiver type and selected field. The receiver can differ from
the field's declaring base type. Implicit member writes without an active range
keep the ordinary expression exporter's omission behavior; adding this observer
must not make those valid modules fail. Reduced exports withhold these families.

`member-receiver-contexts` adds a `member-receiver-context` property containing
`statement` or `preprocessor`. The latter agrees with the independently emitted
`preprocessor-expression=1` marker on that E observation. A type query can occur
without an ST or while another statement remains open; neither case creates a
new statement or proves runtime execution. The reader checks the selected field,
receiver type, module, relationship and actual optional statement ownership.

`declaration_observations_probe.bas` and `declaration_observations.py` preserve
these relationships in the normal semantic-sidecar runner. They compare enabled
and disabled generated code on each requested backend, verify native/stable
receiver datatype encoding, and include inherited fields, implicit writes and a
member-valued optional default. The fixture is not executed because it includes
an intentionally negative string index.

Generic native `CONV` nodes have conceptual operation `cast` and kind `builtin`.
Their raw AST operator remains `-1`: the CAST union contains conversion flags,
not an operator field. A GAS64 wide conversion can already be a dereferenced
helper result when exported; E describes that actual tree while EX retains the
accepted source cast. Original scalar initializer inputs include `Integer<128>`
and `UInteger<128>` in both DIM and VAR paths. These are type and operand facts;
they do not extend the existing 64-bit semantic value carrier.

## Written declaration types and native numeric bytes

`written-type-shapes` is available with full models, macro provenance and an
explicit `-semantic-extra-facts type-shapes` request. Without that request,
written type frames and rows, including closure counts, are omitted and both
`written-type-shapes` and `written-type-root-origins` are unavailable.
It describes the type syntax selected by the declaration grammar, rather than
expanding a resolved alias graph. Native callback parameters/results are children;
named aliases and `TypeOf` remain leaves. Array wrappers follow the actual
declarator or formal that owns them. An omitted or suffixed legacy declaration
cannot attach its array to a preceding callback type.

The serial parser tracks `cSymbolType` frames even in ignored expression and
alias-definition contexts, preventing their nested callback types from leaking
into declaration roots. No parser AST pointer is retained. Frames are bounded
at 64 levels and accepted nodes at one million per module. Module reset clears
all frame, count and last-root state.

Each `K symbol` opening `type-shape-open:<id>` reserves its observation identity
before recursively parsing children. The matching `type-shape-input:<id>` has
twelve tab-separated fields:

1. Root identity.
2. Parent identity, or zero for a root.
3. Statement identity.
4. Source-context identity.
5. Written kind: primitive, named, typeof or callback.
6. Explicit pointer levels.
7. Formal array flag.
8. Explicit calling-convention flag.
9. Foreign-language callback context flag.
10. Direct child count.
11. Generated-source flag.
12. Accepted module ordinal.

`LOC source-context` retains the exact written range. A separate
`type-shape-array:<id>` links a declaration root to its actual array rank.
`accepted-type-shape-count:<module>` and
`accepted-type-shape-array-count:<module>` close both families, including empty
ones. Readers reject duplicate openings, inputs and closures. Complexity weights,
thresholds and recommendations belong to the consumer.

`native-byte-conversion-inputs` is available in full models with an explicit
`-semantic-extra-facts native-bytes` request. Without it, the operation family
and its count are omitted and the capability is unavailable. Generic original
operand expressions remain available to other consumers. It preserves the
selected MKD/MKS/MKI/MKL/MKSHORT/MKLONGINT and string CV operations. Numeric CV
reinterpretation overloads do not consume a byte sequence and are excluded.
Integer string decoders can fold to constants, so the observer keeps a distinct
result occurrence and its original operand before lowering.

An `H expression` edge with role `native-byte-input` links the result to the
original operand. Five result properties record `native-byte-kind` (pack or
unpack), `native-byte-width`, `native-byte-token`, `native-byte-operand` and
`native-byte-callee`. Folded decoders have callee zero; runtime forms retain the
selected procedure even through an INTEGER conversion wrapper. Independent
operator LOC/MR facts retain source attribution. `native-byte-count:<module>`
closes the family. Byte-order intent and portable-format advice are not compiler
facts.

CVI/MKI explicit widths are restricted to 16, 32 and 64 bits, matching the
implemented runtime helpers. The general integer type parser also supports 128
bits; that does not provide a 128-bit byte-conversion helper. Unsupported widths
produce an ordinary invalid-size diagnostic before runtime-call selection.
Ordinary Integer<128>/UInteger<128> behavior and runtime libraries are unchanged.

The canonical Python `Model` checker validates both native and stable-v1 models.
The observer regression also checks the exact stable-v1 wire slots while using
the full reader for payload, ownership, source revision and capability checks.
GCC, Clang and gas64 controls compare emission with observations off/full and
verify unavailable contracts in bindings mode. Neither observer changes the
semantic schema or inserts a private capability-number reservation range.

### Physical written-type roots

Capability `written-type-root-origins` accompanies full written-type capture.
The generated flag in a type-shape payload includes generated descendants. It
does not by itself say that the root was supplied by a macro. The root role's
own `MR` record identifies that distinction.

A physical root retains its ordinary `LOC` range when both endpoints are
physical. If a generated child supplies the final token, its root `LOC` covers
the first physical keyword instead. That keyword is a diagnostic anchor, not
an editable range through expanded text. A wholly generated root retains its
own macro origin without an invented contiguous physical type range. Reduced
exports mark this capability unavailable. The regression covers inline roots,
generated parameters, wholly generated roots and generated result endpoints in
native/stable models across GCC, Clang and gas64 without changing emission.

## Driver module inputs

Full models advertise `driver-module-inputs` when the native driver has supplied
the module snapshot. Its properties belong to that module's global namespace.
Bindings and expression models mark the capability unavailable and omit these
properties. Earlier schema-27 producers can omit the whole family.

`driver-module` is the committed module ordinal. `driver-role` is `main`,
`secondary`, `resource`, or `archive-metadata`, selected from the actual driver
call. `driver-main` preserves the main flag independently of the source name.
`driver-ordinal` is the one-based source input ordinal, or the native driver's
`-1` sentinel for generated resource and archive modules. `driver-source`,
`driver-object`, `driver-entry`, and `driver-outtype` retain the selected source,
planned object, entry override, and output policy before source parsing.

`producer-version` matches the header. `producer-build-date` is the configured
ISO build date. `producer-source-sha1` and `producer-fork-id` preserve the build's
configured strings, including empty values when unavailable. They do not claim
a digest of the running executable.

`driver-input-count` closes a contiguous zero-based list of `driver-input-N`
properties. Each value contains a category, one tab, and the original value;
the ordinary wire escaping preserves both that separator and any input bytes.
Categories distinguish source, resource, explicit object, and archive inputs
from objects planned for source or resource compilation. Other categories
retain predefines, preincludes, include search order, requested libraries and
paths, exclusions, compiler paths, tool prefixes, extra tool options, source
command-line options, and driver flags. Order is preserved within each native
list, including repeated include paths. The order of categories does not
reconstruct the original argument sequence.

At module completion, `driver-module-library-count` and
`driver-module-library-path-count` close their corresponding zero-based
`driver-module-library-N` and `driver-module-library-path-N` lists. These include
accepted source directives. Requests do not prove that a linker searched or
selected an archive. FILE, SRC and D continue to describe consumed source;
unopened objects, archives and headers do not become source dependencies merely
because they occur in the input snapshot.

Snapshots are bounded to 65,536 input entries, copied before parsing, replaced
on restarts, and released at invocation shutdown. Namespace, module, count,
ordinal and capability checks reject incomplete or foreign observations even
with corrected transport totals. Generated resource and archive BASIC ranges
cannot authorize edits to user input. Preincluded user headers retain their
ordinary physical source eligibility. The original XPM input remains protected
after conversion changes the driver's source filename.

## Native parser expression observations

`parser-expression-observations` identifies a common observation phase in full
and expression-only exports. The expression grammar emits these receipts at
its native result callbacks. Original-input and selected-operand snapshots
remain separate E observations; their additional full-mode facts do not imply
that another source operation was parsed or executed.

`K expression <E-ID> parser-observation:<ordinal> <payload>` links one callback
to the typed E result that accepted it. Ordinals start at one per module. A
deduplicated E result can retain several callbacks. The payload contains twelve
tab-separated fields, with the ordinary percent-byte encoding applied once to
each textual subfield before the outer K value is encoded:

1. Original callback source path.
2. Start line.
3. Start column.
4. End line.
5. End column.
6. Actual AST class.
7. Actual raw operator or -1.
8. Actual native dtype, including qualifiers.
9. Native type spelling.
10. The grammar's requested operator override or -1.
11. `sha256` when a canonical constant value is known, otherwise empty.
12. The SHA-256 of `value-kind`, one TAB byte, and its canonical C value text,
    or empty when the value is unavailable.

These original callback coordinates can describe replacement tokens and are
not an editing range. E and LOC retain their separately validated source
projection. A macro endpoint maps through its written invocation; an ordinary
endpoint beyond that invocation remains part of the complete expression span.
Internal macro observation identities remain unique when provenance records
are omitted.

Observation identities are invocation-local allocation IDs, independent of
record totals. They need not be contiguous or equal a record position. Discarded
parse attempts can leave gaps. Record counts and native E checkpoints retain
their separately documented counting semantics.

`K expression <last-module-E-ID> parser-observation-count <count>` closes the
module sequence, including zero when a module has only other E snapshots. A
module with no E records has no callbacks and needs no expression-owned closure.
Readers reject duplicate or missing ordinals, foreign results, inconsistent
AST/type/value fingerprints and missing closures. Bindings-only exports mark
the capability unavailable and omit these properties. Expression-only exports
allow only this narrowly defined K family; full symbol, AST and constant-value
records remain omitted. Fingerprints retain comparison evidence without
copying literal payloads into the reduced model.

The native source audit compares these ordered, validated parser sequences
exactly across modes, in addition to unchanged emitted code and dependencies.
For older producers without the capability it retains the earlier exact E
comparison. It does not derive a parser trace by selecting overlapping ranges,
discarding unmatched observations, or treating all full-mode snapshots as the
same semantic phase.

## Source DATA streams and selected READ/RESTORE targets

`source-data-streams` is available for full exports. The family uses `K` rows
owned by the module's global namespace. Bindings and expression exports mark
it unavailable and omit its rows. Each module ends with `data-counts:<module>`:
five tab-separated counts for source groups, source items, lowered descriptors,
READ destinations and explicit RESTORE statements. Each count is bounded at
one million. Zero counts close an observed empty family.

Source group, READ and RESTORE identities start at one in each module. Item
ordinals start at zero within their group. Every item has one original-value
row and one lowered-payload row, in source order. Field lists below are the
decoded `K` value; embedded value text is percent-escaped inside that value.

| Property | Fields |
| --- | --- |
| `data-group:<group>` | statement, source context, descriptor symbol, source item count |
| `data-item:<group>:<ordinal>` | kind, datatype ABI code, subtype symbol or zero, original expression or zero, value kind, escaped value text, address symbol or zero, signed byte offset |
| `data-payload:<group>:<ordinal>` | stored unsigned 16-bit tag, escaped numeric runtime text |
| `data-descriptor:<symbol>` | previous descriptor or zero, selected label or zero, source group or zero, total cell count |
| `data-read:<read>` | statement, source context, destination ordinal within READ, original destination expression |
| `data-read-runtime:<read>` | selected runtime procedure symbol |
| `data-restore:<restore>` | statement, source context, requested label or zero, selected descriptor symbol |

Item kinds are `number`, `string`, `wide-string`, `address` and `qb-raw`.
Numeric and string values use the ordinary constant kinds. Narrow values
preserve exact bytes, including embedded NULs; wide values preserve native
decoded units. Address items retain the actual OFFSET symbol and byte offset.
Numeric runtime text comes from the compiler's actual conversion during DATA
lowering. A value wider than the constant wire kinds remains unavailable in
the original-value fields; its datatype and actual lowered text remain.

QB DATA stores uninterpreted token text after the language's trimming and
single-token quote removal. Its expression identity is zero. Macro names and
operator-like text in that mode do not become evaluated expressions. Empty
fields retain their empty value without inventing a written token range.
Ordinary DATA items link to distinct original expression snapshots. These
snapshots are separate from the common parser observation phase and retain
expression macro provenance. `data-item` and `data-read` LOC roles attach
verified physical ranges to their actual source contexts; expanded items do
not acquire editable ranges. Available endpoint macro origins use the same
roles on the global namespace.

Descriptor rows follow actual construction order. Each source group has one
extra terminal LINK cell; that cell has no source item or original expression.
Compiler-created empty descriptors have group zero and exactly one LINK cell.
`H symbol <previous> symbol <next> data-next 0` records the actual forward
runtime link. The C emitter's reverse declaration list is not source order.
A label belongs to the descriptor selected by `astDataStmtAdd`, including an
empty descriptor when the native compiler selects one there.

READ observes each original destination before runtime lowering consumes it.
Its runtime property has a matching namespace-to-procedure `H` relation whose
role is `data-read-runtime:<read>`. Explicit RESTORE records the descriptor
actually passed to the runtime, including forward-label placeholders and
empty first descriptors. Generated cursor initialization has no source
RESTORE identity. These facts do not predict a runtime cursor through branches,
loops or procedure calls, and do not invent retained DATA AST nodes.

The independent reader requires complete groups, dense source order, matching
original expression types and values, same-module statements and symbols,
native descriptor links, selected runtime relationships and count closure.
It refuses missing or fabricated items even after transport totals are fixed.

## Selected backend identifiers and object symbols

`selected-emission-names` is available in full models. The compiler observes
names already selected by its native emitter or assembler-name path; exporting
the model never requests a name for an unused source declaration. Procedure
pointer types have no emission-name observations. Bindings and expression
models mark the family unavailable and omit its properties.

`K symbol <symbol> emission-name:<ordinal> <value>` has four tab-separated
fields: stage, state, escaped spelling and reason. The ordinal is dense across
the module, starting at one. Each symbol has at most one observation per stage.
The stage is `c`, `llvm`, `gas`, `gas64` or `object`. C and LLVM stages retain
the exact selected backend identifier; assembler stages retain the selected
assembler spelling. The `object` stage is separate because an encoded C token
or quoted LLVM identifier is not an object symbol.

State `selected` requires a nonempty spelling and an empty reason. State `none`
has an empty spelling. Reason `automatic-storage` describes a local variable
without a separate object symbol. Reason `c-constant-static-value` describes
a C backend elimination of a local static object-pointer binding whose
procedure-address value is constant and whose storage is unobserved. The
source symbol retains its declared type and static/local attributes. Debug,
opaque, mutable, escaped and public storage keep their ordinary observations.
State `unavailable` has an empty spelling and one of these reasons:

| Reason | Meaning |
| --- | --- |
| `c-local-static` | The C compiler selects the local static object's final name. |
| `llvm-private` | LLVM's assembler printer selects private-label spelling. |
| `backend-intrinsic` | An intrinsic identifier can be rewritten or inlined. |
| `backend-tls` | TLS object adaptation remains owned by the target toolchain. |
| `assembler-quoted` | An escaped assembler alias has no verified decoded object name. |

The full model records compiler-known C aliases, platform prefixes, Windows
stdcall/fastcall decoration, and LLVM's explicit-name escape at the actual
selection points. Clang and LLVM libc mappings are observed after selection.
A GCC builtin identifier alone does not prove a corresponding object symbol.
These observations do not establish that an external tool retained a symbol,
that a linker selected a library, or that any runtime address was resolved.

`emission-name-count:<module>` on the global namespace closes the sequence,
including zero observations. The producer and reader bound it at one million
events and each spelling at 65,536 bytes. A missing symbol/stage observation
means that its name was not observed; it is not a request to derive a name from
the alias. An earlier `procedure-object-symbol-state` remains a snapshot at
symbol export and can precede a later emission-name observation.

`procedure-linkage` retains the accepted procedure mangling policy independently
of its calling convention. `variable-linkage` now retains the same policy for
all variable snapshots, including definitions and local storage. The `T` alias
field remains source linkage information and is not object-name evidence.

Native tests compare selected identifiers with emitted text, compare complete
objects with export off and on while keeping intermediate filenames stable,
and check object symbols with `nm`. Target cases cover Windows x86 decoration,
Darwin prefixes and ELF x86 names. When LLVM tools are present, they also check
COFF and Mach-O symbols without requiring foreign runtime libraries. The
independent reader rejects malformed stages, false unknown states, foreign
owners, procedure-pointer identities, duplicate observations and damaged
closure after transport totals are corrected.

## Namespace import observations and binding contexts

`namespace-import-observations` is available in full models. It records accepted
USING operands in source order and the relationships actually created by the
native importer. It does not perform another lookup. Properties belong to the
module's global namespace; IDs start at one independently in each module.

| Property | Decoded value fields |
| --- | --- |
| `namespace-using:<id>` | statement, source context, construct or zero, current lexical table owner, current lookup namespace, selected namespace, first binding or zero, last binding or zero, `written` or `expanded` |
| `namespace-using-result:<id>` | native success flag, new relationship count |
| `namespace-import:<id>` | native import symbol, target namespace/type, destination namespace/type, lexical lifetime owner, USING ID or zero, refresh ID or zero, observation statement or zero, observation source context or zero, observation construct or zero, `created` or `preexisting` |
| `namespace-import-remove:<id>` | observation statement, source context, construct, native hash-only flag |
| `namespace-import-state:<id>` | `removed` or `retained` |
| `namespace-refresh:<id>` | reopened namespace, observation statement, source context, construct |
| `namespace-refresh-result:<id>` | new relationship count |
| `namespace-visibility-counts:<module>` | USING count, observed relationship count, removal count, refresh count |

A USING success flag is the importer's actual return value. Duplicate imports
can succeed without creating another relationship. Parent/self imports can
return false without a parser error. Each accepted operand retains its own
outcome. Requests can create transitive relationships, while reopening a
namespace can propagate newly added imports into existing importers. The
refresh IDs distinguish those updates from new written USING operands.

An import symbol's lexical table controls its removal. Its destination instead
owns the native namespace import list. Procedure and block imports can have
different lexical and destination owners, so a relationship does not by itself
prove visibility outside the current scope. `retained` means that removal was
not observed before module capture ended; it does not imply global visibility
or an unbounded lifetime. Relationships created before capture are marked
`preexisting` when first observed before removal, without inventing a source
creation event.

USING source ranges use `namespace-using:<id>` LOC roles on the actual source
context. Expanded operands receive no editable physical range. Their optional
binding interval names the original namespace/qualifier bindings emitted by
the parser, including the existing binding macro origins. Repeated includes
retain distinct source occurrence IDs even when they share a file revision.

`binding-scope-contexts` independently closes the context of every full-model
binding. `namespace-binding:<B ordinal>` has six fields: current statement or
zero, source context or zero, source construct or zero, lexical table owner,
current namespace, and current hash-table owner. These are the native parser
context at binding capture, not the selected symbol's ownership or a claim
about the namespace searched by qualified/member/WITH resolution. Symbol
ownership and receiver/selection facts retain their separate contracts.
Nested type and anonymous aggregate fields can belong to a different storage
owner while binding capture still uses the enclosing parser table. Consumers
must preserve that distinction rather than inventing an extra lookup scope
from layout ownership. Unscoped enums can also create an implicit native
import relationship with no written USING request.

`namespace-binding-count:<module>` closes this complete binding set, including
zero bindings. Source construct IDs distinguish reopened namespace occurrences,
scoped enums, anonymous aggregates and out-of-line bodies while native symbol
identities can remain shared. Bindings/expression-only exports mark both
capabilities unavailable and omit these properties. Requests, relationships,
refreshes and binding contexts are bounded independently at one million;
the ordinary staging and record limits still apply.

The independent reader checks native relationship links, lexical ownership,
source/module identities, request/refresh nesting, exact result counts, removal
states, binding context completeness and closure. A retained relationship is
never promoted to an unconditional visible import by the reader.


Full models advertise `accepted-source-declaration-order`. Namespace-owned
`accepted-source-declaration:<ordinal>` properties retain eight fields:
receipt kind (`binding`, `declaration`, or `macro-point`), receipt identity,
selected symbol, native symbol class, native statement counter, source statement,
source occurrence and configuration. Ordinals restart in each module. The
`accepted-source-declaration-count:<module>` property closes the sequence,
including modules with no accepted declarations.

These are acceptance observations across all published B declaration and DCL
routes. Named formals can own both receipts, and header formals can be accepted
before the procedure declaration. This order therefore differs from lexical
sorting. Macro names without a usable physical range retain their actual
expansion identity as `macro-point`; no identifier range is manufactured.
The `accepted-macro-declaration-order` capability covers that route separately.
Compact models omit macro-point receipts and mark that coverage unavailable.
Generated special members and temporaries gain no source declaration merely
because they appear in the symbol table. The reader requires each published
B declaration and DCL exactly once in encounter order, with matching symbol,
class, module and provenance. Reduced modes advertise unavailable coverage.


A wide literal can receive multiple ordinary T/NT snapshots while live payloads
are loaded and final symbol tables are traversed. Its target-wide prefix,
unit width and termination kind are immutable for the selected module/backend
and are published once per symbol identity. Repeating those properties remains
invalid input to the reader. The publication cache resets with module symbol
identities; it does not suppress mutable symbol snapshots.



The independent FBCDIA diagnostic transport also advertises `unclosed-procedures`.
When the actual parser reaches EOF with a procedure on its compound stack, the
reported error carries `unclosed-procedure` context. An inner unfinished block
can supply the primary error code while its enclosing procedure remains open.
This observation does not authorize recovered AST facts. Physical EOF coordinates
come from the lexer; unmatched constructs are never inferred from source spelling.

The independent FBCDIA transport also advertises `error-resume-next-syntax` for each module. Its matching error kind is emitted by the ON parser when the original grammar rejects ON ERROR RESUME NEXT, including local forms. The parser-selected opening point preserves physical coordinates across continuations and #LINE. It does not make the rejected AST authoritative; the normal compiler error and recovery remain unchanged.


## Macro token offsets and preprocessing identifier inputs

Schema 27 capability `macro-expression-token-inputs` supplies expression K
properties `macro-input-unit:<invocation-id>`. The value is the zero-based
replacement unit offset of the expression's first token. It is independent
of physical file columns and comes from the lexer position before token
consumption. Nested replacement starts retain their observed parent offsets.
The offset must be smaller than the invocation's ME unit count. MS segments
identify whether that start belongs to a normal parameter substitution,
stringification, or definition text. A grouped CALL observation may start at
a definition-supplied parenthesis; consumers must not treat every consumed
argument token as the CALL's origin. No physical edit range is implied.

Capability `preprocessor-identifier-inputs` supplies three expression K
properties: `pp-identifier-name`, `pp-identifier-symbol`, and
`pp-identifier-branch`. These describe an actual atom lookup while evaluating
a preprocessing condition. Symbol zero means the parser failed to resolve
the identifier and converted its spelling to a string constant. A quoted
string with the same value has no lookup receipt. Named constants retain
their selected symbol even after folding. The branch must be a PPB in the
same module, and all three properties must be present together. DEFINED
probes remain separate PPT observations. Inactive expressions are not
invented or evaluated by these observers.

## Accepted physical line comments

Capability `accepted-line-comment-markers` is available in full models.
`COM <identity> <configuration> <kind>` observes a comment actually accepted
by the parser or preprocessing reader. Kind is `apostrophe` or `rem`. Each
observation owns one `LOC comment <identity> marker` in its original opened
source occurrence. The marker is one or three UTF-16 units respectively;
byte coordinates remain encoding-dependent. Logical remaps do not replace
these physical coordinates. An accepted REM option operand or typed identifier
does not become a comment merely because the lexer recognizes its spelling.

`K symbol <global-namespace> accepted-line-comment-count:<module> <count>`
closes coverage, including modules with zero observations. Readers must check
the count, configuration/module ownership, original marker bytes and fresh
source revisions before applying presentation policy. Repeated observations
of a physical preprocessing marker are possible and remain separately counted;
diagnostic consumers can deduplicate identical original sites.
An invalid encoded unit elsewhere on the line leaves the accepted marker's
location `unverified`, with byte offsets -1. It remains counted, and edit
planning refuses that location.

Detached parser probes, inactive unparsed text and synthetic replacement
characters are excluded. Definition comments are observed while physically
read. These hooks neither copy comment bodies nor change scanner state, AST
selection, preprocessing output or backend emission. They are inert without
full export. Older readers need the additive COM shape and comment LOC domain
before consuming this capability; unsupported readers must refuse, not guess.

## Original procedure declaration spellings

Capability 104, `procedure-declaration-spellings`, is available only in full
models with macro provenance. Each existing `procedure-abi-input:<identity>`
has a paired `K symbol <procedure> procedure-declaration-spelling:<identity>
<accepted-name>` property. SUB, FUNCTION and named PROPERTY headers retain the
parser's accepted case-preserving identifier, limited to FB_MAXNAMELEN.
Constructors, destructors and operators retain empty text because their names
are grammar-controlled. Original prototype and body occurrences remain separate
even if they resolve to the same symbol, including wholly generated headers
which have no ordinary DCL range.

Source, statement, role, LOC and MR ownership come from the paired ABI receipt;
the new property has no independently invented location. Readers must require
one name per ABI occurrence, check the selected procedure kind and identity,
verify ordinary source case against fresh FILE bytes and use genuine MI/MR
anchors for generated names. Missing receipts are unknown, not clean lowercase
names. Compact, bindings-only and expressions-only models advertise unavailable
and emit no new properties. This observation does not change name resolution,
signature merging, symbol layout, evaluation or backend emission.

## Original member declaration spellings

Capability 106, `member-declaration-spellings`, is available only in full models
with macro provenance. `K symbol <member> member-declaration-spelling:<identity>`
contains four tab-separated payload fields: accepted statement identity, source
context identity, `field` or `constant`, and the original case-preserving parser
identifier (limited to FB_MAXNAMELEN). The occurrence's source-context LOC and
symbol MR use the same property role. A generated field retains its real macro
identity even when it has no physical identifier extent. Static members already
have original variable declaration spellings through capability 102.

An `accepted-member-name-count:<module>` K property on the module's root
namespace closes each accepted field/constant occurrence set. Readers must
require the count even when it is zero, validate statement/source/module and UDT
ownership, and match every ordinary or generated declaration occurrence. Constant
T snapshots have no storage owner; their S namespace identifies the actual UDT.
Promoted anonymous fields use final T ownership. Native enum-element inputs
distinguish enumerators from explicit CONST declarations.

Physical case must be checked against fresh FILE bytes for quiet and exempt
names as well as reported names. Macro invocations are anchors, not editable
member identifiers. Compact, bindings-only and expressions-only models advertise
unavailable and emit neither new spellings nor completion counts. The observer
does not alter grammar, symbol lookup, layout, executable ASTs or backend output.

## Parsed expression input coverage

Full schema-27 models advertise `parsed-expression-input-coverage` and
`parsed-iif-input-counts`; compact, bindings-only and expressions-only models
advertise both as unavailable. For each statement, the owning symbol has three
K properties:

    parsed-operand-count:<statement-id> <EX operation count>
    parsed-expression-inputs:<statement-id> available|unavailable
    parsed-iif-count:<statement-id> <parsed IIf input-group count>

The counts are emitted even when a statement has no expression operations.
Readers compare the operand count with EX rows owned by that statement and the
IIf count with its parsed-IIf H groups. `available` is emitted only when the
parser's operand captures match the exported operations and expression
observation did not mark an input identity or source interval missing. An
unavailable status stays explicit; consumers must not infer completeness from
the presence of some EX rows. IIf inputs use H records rather than EX operation
records, so their count has a separate capability and receipt.

An ordinary pointer field assignment can be parsed outside an expression
range. Its optional receiver observation adds no operand to the statement.
Skipping that observation leaves the coverage of a macro such as
`p->flags Or= 1` intact. A missing required operand still makes coverage
unavailable, so readers can request expanded source when needed.

These additive receipts let compiler-backed rules distinguish an empty parsed
input set from an incomplete export. They add no AST code and change no parsing,
lowering, diagnostics or generated output. Older schema-27 models remain
readable, but without the capabilities they cannot establish complete parsed
expression input coverage.

## Numeric literal payloads carried through macros

Full models with macro provenance advertise `macro-numeric-payloads`.
`K expression <id> original-float-provenance` is an escaped three-field value:

    source|transported|generated, macro-attempt-id-or-zero, replacement-unit-offset

Source literals use zero for both macro fields. Transported literals retain an
observed decimal payload from a macro definition or argument. Generated
literals were re-lexed from replacement text without that original payload; a
token paste, for example, does not become source spelling merely because its
result parses as a float. The attempt and zero-based offset must agree with the
existing `MI`/`ME`, `MR`, and `macro-input-unit` observations.

This provenance accompanies the existing bounded `original-float-text` fields;
it never replaces the canonical token text, selected type or runtime value.
Original payload observation remains limited to 1024 characters and marks
truncation with `original-float-text-complete=0`. Replacement-unit offsets are
measured in the preprocessor buffer, separately from physical file columns.
The observer carries payloads through aliases, nested and repeated arguments,
and trimming, while keeping token pastes generated. It does not alter numeric
scanning, suffix handling, warnings or backend output. Compact modes and full
models without macro provenance advertise this capability as unavailable.

## Native call argument chains

The existing `CALL` `argument-count` property describes the actual right-edge
chain of `ARG` nodes. Each `ARG` owns one argument operand in its left subtree;
that subtree can itself contain a nested call and its arguments do not belong
to the outer call's count. The independent reader verifies that each `ARG` is
owned by a `CALL` or preceding `ARG` through a right edge and that the count
matches the complete chain. This check uses the compiler's AST relationships,
does not infer formal arity or source order, and needs no new capability.

## Selected non-field member reference roles

Capability 117, `selected-nonfield-member-roles`, is available in full models
with macro provenance. Binding-only, expression-only and macro-compact modes
advertise unavailable and omit the family. Capability 115 remains field-only.
The selected non-FIELD member owns these immutable properties:

| Property | Payload |
| --- | --- |
| `selected-nonfield-binding-<B ordinal>` | role, receiver aggregate S identity |
| `selected-nonfield-reference-<reference identity>` | role, receiver aggregate S identity, MI identity |
| `selected-nonfield-count:<module identity>` on the global namespace | complete occurrence count, including zero |

Payloads use escaped tabs within one K value. These annotate existing B/MR
observations rather than duplicate them. `expression` preserves object-member
grammar even when constants fold or static calls discard their instance.
`type` identifies type-member queries and calls resolved through a type qualifier.
`symbol` is other identifier resolution without an object receiver and uses zero.
Direct type-qualified static data/constants can follow that symbol-only parser
path. These roles do not assert runtime evaluation or an active union field.

The receiver is an aggregate type identity. It need not be the declaring owner:
the call parser retains it before an inherited-owner conversion and when it
constructs implicit THIS. Nested calls have separate receiver state even when
macro replacement tokens share an invocation anchor. Only a selected overload
gets the call binding; explicit CONSTRUCTOR/DESTRUCTOR selections no longer
export a second unselected overload-head binding.

Members include static data, constants, methods, enums and other declarations
owned by an aggregate. Enum owner chains are bounded at 64 levels; procedure
locals are excluded. Readers validate exact existing B/MR associations,
same-module aggregate receivers, immutable uniqueness and complete counts.
Original LOC/MR records retain physical and macro origins. An older producer
without capability 117 makes no occurrence-coverage claim.

The independent reader and native reader validate this optional family. Tests
cover GCC/Clang/LLVM emission parity, binary/text parity, queries, inherited and
implicit receivers, mixed-role macros, enum scopes, keyword overload selection,
reduced modes, empty families and 42 independently damaged controls. The private
producer is retained separately from the installed compiler.

## Counted preprocessing assertion scopes

Full models advertise `counted-preprocessor-assertions`. Assertion expressions
are consumed by the actual `ppAssert()` parser, including TYPEOF strings and
macro-expanded inputs. They do not open conditional branches. An enclosing
language statement can remain active, so ST absence or inherited OWN does not
establish assertion ownership.

The producer writes these additive K observations in native record order:

```text
K  symbol  namespace-id  pp-assert-input:module:ordinal  preceding-E-count
... records emitted while parsing and consuming this assertion ...
K  symbol  namespace-id  pp-assert-end:module:ordinal    preceding-E-count
K  symbol  namespace-id  pp-assert-count:module          assertion-count
```

Tabs separate fields. The last count is emitted once at module completion,
including zero when no assertion was observed. The owner is the module's real
global namespace, not a procedure, alias or invented statement. Ordinals start
at one and are dense within each module. A checkpoint counts all preceding E
records in the whole model; it is not an expression identity. Opaque identity
remapping therefore does not alter a checkpoint.

Readers validate canonical nonnegative checkpoint/count values, input order,
matching LIFO endings, namespace/module ownership and complete module counts.
Each checkpoint must equal the number of earlier E records at its actual
position. A missing count, missing boundary, wrong owner, reordered boundary or
unavailable advertised capability is an incomplete model. Nested scopes are
permitted and reader storage grows only with observed nesting.

The validated interval marks its E records as preprocessing inputs. Literal
policies use that positive ownership before applying runtime literal-origin
requirements; they continue checking every other original string expression.
They do not identify TYPEOF by spelling, recognize generated string values, or
exempt a root merely because it lacks statements. Older models without this
optional capability supply no assertion mask and retain the existing origin
checks. Reduced export modes do not emit assertion observations.

The text wire format, binary row order and stable-v1 datatype ABI are unchanged.
Focused native and independent-reader controls cover both targets and both
transports, real runtime adjacency, callback assertions, ordinary numeric
assertions, assertions inside conditional branches and malformed boundaries.
This family describes parser ownership, not runtime execution or assertion
truth after a failed compilation.


Full models advertise `accepted-source-declaration-order`. Namespace-owned
`accepted-source-declaration:<ordinal>` properties retain eight fields:
receipt kind (`binding`, `declaration`, or `macro-point`), receipt identity,
selected symbol, native symbol class, native statement counter, source statement,
source occurrence and configuration. Ordinals restart in each module. The
`accepted-source-declaration-count:<module>` property closes the sequence,
including modules with no accepted declarations.

These are acceptance observations across all published B declaration and DCL
routes. Named formals can own both receipts, and header formals can be accepted
before the procedure declaration. This order therefore differs from lexical
sorting. Macro names without a usable physical range retain their actual
expansion identity as `macro-point`; no identifier range is manufactured.
The `accepted-macro-declaration-order` capability covers that route separately.
Compact models omit macro-point receipts and mark that coverage unavailable.
Generated special members and temporaries gain no source declaration merely
because they appear in the symbol table. The reader requires each published
B declaration and DCL exactly once in encounter order, with matching symbol,
class, module and provenance. Reduced modes advertise unavailable coverage.


A wide literal can receive multiple ordinary T/NT snapshots while live payloads
are loaded and final symbol tables are traversed. Its target-wide prefix,
unit width and termination kind are immutable for the selected module/backend
and are published once per symbol identity. Repeating those properties remains
invalid input to the reader. The publication cache resets with module symbol
identities; it does not suppress mutable symbol snapshots.

Full models advertise `native-object-operations`. Namespace-owned K records
preserve actual native builder work. Their ordinals describe construction
observations, including generated procedures; runtime order remains in the
procedure AST and its evaluation/control-flow records.

| Property | Value fields |
| --- | --- |
| `native-object-operation:<ordinal>` | enclosing construction or zero, operation kind, construction-context procedure or zero, aggregate owner, target storage/member or zero, selected special member or zero, native options, native selection error code or generated operator opcode, statement or zero, source occurrence or zero, configuration or zero |
| `native-object-choice:<operation>:<ordinal>` | native choice category and selected value |
| `native-object-selection:<operation>` | actual parsed constructor, native selected-call class |
| `native-object-end:<operation>` | supplied native root flag, root class (zero when absent), outcome, native choice count |
| `native-object-nodes:<operation>` | retained N root links, including zero |
| `native-object-counts:<module>` | operation, return, choice, parsed-selection and retained-root counts |

Kinds distinguish base/member/union/vptr initialization, complete/field/base/
deleting destruction, function-result initialization, default/implicit/reused
construction, source constructor chaining and BASE initializers, generated
member declaration/body/copying, and excluded fields. Options have a meaning
specific to the kind: field initialization selects no initializer tree (0),
dynamic bounds (1) or an initializer tree (2); destructor calls retain their
forced-direct flag; implicit construction retains its native argument mode;
generated declarations retain native procedure attributes and operator code;
generated bodies distinguish copy construction. Other kinds use zero options.
Field exclusions distinguish non-instance members (0), the separately handled
base field (1), and generated-assignment exclusions (2).

Choices preserve the native field policy (including ANY and fake dynamic-array
exclusions), explicit/default/plain base initialization, actual direct/virtual
destructor dispatch, the real constructor access check, generated copy routes
and source constness, merged union member order/byte extent, and the selected
vtable. The observer never reruns overload resolution or constructor selection.
Outcomes distinguish built roots, empty results, shallow copies, errors, reused
calls, skipped members and completed groups. A shallow copy selects no invented
constructor. An unused private procedure can contain built operations while its
PH record correctly reports no emission.

Node-owned `native-object-operation:<operation>` properties with value 1 link
actual retained roots. Immutable private attachment chains survive cloning and
allow one root to retain nested construction observations. A parsed CALL and
its enclosing TYPEINI can both belong to one source base-initializer event.
Zero retained roots does not assert that an operation was optimized away or
that it never executes. Source construction and final N classes can differ
after native AST updating. Generated member bodies name actual procedure
phases; they gain no written identifier binding from these records.

The separate `native-base-subobject-fields` capability closes symbol-to-symbol
`base-field` H relationships against every U base type. U continues to name the
declared base type; H names the actual hidden storage field used by lowering.
The reader also follows explicit `anonymous-parent` edges when the native
member visitor flattens anonymous aggregates but fields retain their lexical
owners. It rejects unrelated fields, contradictory selected members, missing
native choices, incomplete module/root counts and unavailable-mode records.


Full models advertise `native-ir-control-flow`. This is a second graph at the
outer IR dispatch boundary. The existing CB/CN/CE/CL records remain the
pre-load AST-root projection; a root can contain nested labels and transfers,
so that projection is not the complete emitted control-flow graph.

`backend/ir-observe.bas` delegates each selected callback exactly once. It
preserves null callbacks and original return values, and restores the original
vtable at IR shutdown. Installation uses the requested sidecar state because
IR initialization precedes the module transaction. Capture itself requires an
active full module. Ordinary compilation uses the original vtable. Nested
backend implementation callbacks stay inside the outer atomic IR operation;
this graph does not claim to enumerate final machine instructions.

Namespace-owned K properties carry the following copied fields:

| Property | Value fields |
| --- | --- |
| `native-ir-procedure:<graph>` | procedure, entry label, selected backend, `outer-ir-dispatch` |
| `native-ir-action:<graph>:<ordinal>` | action kind, block, active native load or zero, raw opcode, direct label or zero, selected call declaration/signature or zero, role or call-return policy, argument bytes or switch case count |
| `native-ir-table:<graph>:<action>` | unsigned bias, unsigned span |
| `native-ir-case:<graph>:<action>:<ordinal>` | unsigned value, actual label |
| `native-ir-address:<graph>:<ordinal>` | actual address-taken label, active native load or zero |
| `native-ir-block:<graph>:<block>` | first action, last action, conservative reachability |
| `native-ir-edge:<graph>:<ordinal>` | source block, target block or zero, edge kind, direct label or zero, exit continuation guard |
| `native-ir-end:<graph>` | action/block/edge/case/address counts, exit label, unknown-transfer flag |
| `native-ir-counts:<module>` | procedure/action/block/edge/case/address counts |

Kinds distinguish ordinary semantic IR operations, labels, conditional/direct/
GOSUB/indirect transfers, switch dispatch, subroutine returns, returned values,
assembly and calls. C/Clang/LLVM result dispatch emits a return; assembly
backends retain a result carrier until the procedure epilogue. Direct and
no-flush labels share actual label ownership. Runtime bounds/pointer guards and
IIf labels introduced after the AST snapshot are therefore represented.

Calls retain `may-return`, `known-no-return` or `runtime-end`. The known policy
comes from the native procedure flag at dispatch. Runtime END uses the
compiler-owned RTL declaration and its registered alias before mangling, not a
classification of arbitrary user/external names. May-return calls have a
possible continuation and an unknown exit; no-return calls have no ordinary
continuation. GOSUB has a real target and a separate possible return
continuation. Subroutine return addresses remain unknown. Assembly has unknown
control effects and only a possible continuation. Indirect/error/resume
transfers do not invent a resolved destination.

Blocks split at actual labels and transfers. Every recorded action belongs to
one dense block range; every direct target resolves to an emitted label in its
procedure. `entry-reachable` means reachable in the conservative graph, never
executed. A disconnected block is `unknown-entry` when opaque transfers can
re-enter it, and `unreachable` only when no such uncertainty remains. Exit guard
values retain a pending fallthrough (1), GOSUB return (7), call return (8), or
assembly continuation (9). Zero denotes an ordinary procedure exit.

The reader reconstructs required edges from independent action/label/table
records, compares their multiset, checks actual load contexts and captured
return flags, verifies reachability, and closes graph coverage against emitted
PH procedures. Repaired transport/module totals cannot hide a missing native
transfer. No register or callback address is exported.

`preload-root-transfer-policies` additionally supplies node-owned
`root-flow-stop` values for known nonreturning calls, RTL END and result-load
roots. Those roots have one procedure-exit CE and no fallthrough. Nested
execution still belongs to the complete IR graph, rather than being inferred
from a root's serializer traversal.


Full models advertise `native-effect-contracts`. Runtime registration copies a
semantic domain, potential-effect mask and original native options into each
procedure's private RTL metadata. New/preliminary procedures clear these
fields. Function-pointer signatures and ordinary user/external declarations
cannot acquire a runtime contract by sharing a spelling or linker alias.

Domains identify compiler-owned memory, math, string, Unicode, array, file,
print, console, graphics, sound, error, profiling, system, GOSUB, DATA, object
and serialization registration families. The vocabulary also includes unknown.
Explicit contracts identify allocation/release, argument reads/writes, runtime
state, external I/O, synchronization, error handling, profiling, process exit,
code execution, computation and control transfer. The unknown bit preserves an
unclassified remainder. These are potential categories, not assertions that an
action executes or every conditional effect occurs.

Numeric math contracts describe BASIC-state computation for explicitly selected
runtime registrations; RND and RANDOMIZE retain their state changes. Host
floating-environment and errno behavior is outside that language-level scope.
The metadata never sets CANBECLONED or changes optimizer policy. Cloneability
and the native throwable flag are separate snapshots; a cloneable null checker
still retains error/control effects. String helpers can consume temporary
storage even when their BASIC value operation appears read-only, so their
unknown remainder is preserved.

| K property | Owner and value fields |
| --- | --- |
| `effect-declaration:<ordinal>` | procedure; provenance, domain, mask, named categories, certainty, native RTL options, `unknown-aliases`, cloneable flag, throwable flag |
| `effect-call:<ordinal>` | module namespace; IR graph/action/load, selected declaration/signature, indirect flag, then the seven contract fields through `unknown-aliases` |
| `effect-operation:<ordinal>` | module namespace; IR graph/action/load, kind, raw opcode, role, uncertainty, `unknown-aliases` |
| `effect-domain:<ordinal>` | module namespace; domain name |
| `effect-definition:<ordinal>` | module namespace; single-bit mask and category name |
| `effect-counts:<module>` | module namespace; declaration/call/operation counts |

A direct runtime call keeps its actual registered declaration contract. Other
direct calls retain unknown effects. Indirect calls retain `indirect-target`
and an unknown contract even when their signature was derived from a known
runtime routine. Assembly retains unknown memory/register/control effects.
Other IR operations keep explicit uncertainty where no operand/alias contract
has been exported. No record assigns a precise pointee or complete alias set.

The reader closes effect declarations against every procedure T snapshot and
call/operation receipts against every actual IR action. It rejects invented
runtime provenance, mismatched masks/names, false indirect purity, fabricated
alias precision and repaired-count omissions. Reduced modes advertise
unavailable effect coverage and omit these receipts.

### Native name lookup

Full and expression models advertise `native-name-lookups`. Binding models mark
it unavailable. Module metadata `native-lookup:<ordinal>` copies the actual
unqualified/qualified name search, including unsuccessful hash probes, keyword
and macro precedence, lexical and namespace imports, type/base/enum precedence,
and the returned native chain. A returned chain can retain several ambiguous
symbols; it does not identify a selected call or a reference binding.

The dense event stream has these tab-separated values:

* `begin`: kind, search ID, parent ID, `unqualified|qualified`, original spelling,
  preserve-case flag, import-search flag, ST, CFG, SRC, last-consumed file/line/
  column, namespace snapshot.
* `probe|decision`: kind, search ID, combined per-search step ordinal, native
  phase or precedence reason, namespace snapshot, result-symbol snapshot.
* `result`: kind, search ID, chain ordinal, native import flag, symbol snapshot.
* `end`: kind, search ID, native token, native token class, result count, return
  route. Qualified searches use -1 for both unavailable token outputs.

A snapshot contains presence, native symbol class, dtype, attributes, procedure
attributes, name, owner name and existing S identity. Null snapshots use class 0,
invalid dtype 2147483648, zero attributes/identity and empty names. Expression
models retain copied facts and use zero S identities. The snapshot reads common
symbol fields, so it does not assume that a symbol being lexed has a finalized
procedure or declaration payload.

The begin point is the last consumed lexer position. Lookup also runs while the
lexer fills a token or performs lookahead, so this point is not an editable range
for the queried identifier. The collector does not request a token, repeat a
lookup, allocate a chain-pool slot, retain a native pointer, or modify a result.
Copied chain nodes remain valid evidence after the native pool is reused.

`native-lookup-counts` closes events, begins, ends, probes, decisions, returned
nodes and open depth. Each module resets the counters. Searches are limited to
1,024 nested scopes and one million events, names to 65,536 bytes, and each result
chain to the native 4,096-slot pool size. The independent reader checks ownership,
step/chain order, route vocabulary, absent results and count closure. The
production guard links the collector without a native lookup implementation and
checks unchanged pointers, copied names, inactive preprocessing/probe gates,
cycle termination and the depth/event boundaries.

Name-search receipts remain separate from symbol-filter receipts and do not
claim coverage of prototype comparison.

### Native symbol filters

`native-symbol-filters` is available in full and expression models and unavailable
in bindings models. It observes the four native filters for class, class and full
type, suffix, and default type. It consumes the existing chain and same-name hash
order. It does not repeat name lookup or add access checks.

Module metadata `native-symbol-filter:<ordinal>` has these tab-separated values:

* `begin`: kind, scope ID, parent ID, filter kind, requested class, requested
  datatype, ST, CFG, SRC, chain presence, head snapshot.
* `candidate`: kind, scope ID, candidate ordinal, native match flag, predicate
  reason, symbol snapshot. The combined ordinal follows the actual native
  traversal across chain nodes and same-name hash links.
* `access`: kind, scope ID, candidate ordinal, actual native allowed flag.
* `end`: kind, scope ID, selected candidate ordinal or zero,
  `selected|denied|not-found`, returned-symbol snapshot.

Snapshots use the eight-field common-symbol format described for name lookup.
The collector returns the original predicate/access integer and symbol pointer.
An inaccessible first match ends the native search; a later accessible symbol
does not become a fallback selection. A candidate is considered only once and a
matched variable requires its actual access check before selection can close.

The native suffix string branch accepts dynamic strings, USTRING, fixed strings
and ZSTRING characters using the datatype-and-pointer mask. The native default
string branch compares the full datatype for a suffixed symbol. An unsuffixed
declaration retains its declaration type under DEF rules. These distinct paths
are preserved in the predicate reason, rather than normalized to one string or
default-type rule.

`native-symbol-filter-policy` contains the native datatype/pointer mask,
suffixed-attribute bit and four string datatypes under the selected type ABI.
`native-symbol-filter-counts` closes event, begin, end, candidate, access and open
depth counts. The collector limits nesting to 1,024 and events to one million.
Its frames retain scalar receipts only. The reader checks actual traversal,
copied predicate inputs, access closure, selected identities and module ownership.
Prototype comparison and explicit name-search/filter/call causal links remain
separate required work.

### Native declaration/prototype matching

`native-prototype-comparisons` observes `symbFindOverloadProc` in full and
expression models. Binding models mark it unavailable. This native routine
matches a declaration or definition against existing procedure signatures. Its
selected result does not assert that a procedure was called or executed.

Module metadata `native-prototype:<ordinal>` has these tab-separated values:

* `begin`: kind, scope ID, parent ID, native options, ST, CFG, SRC, overload-head
  snapshot, query-procedure snapshot, head declared parameter count, query
  declared parameter count. Nonprocedures use -1 for unavailable counts.
* `candidate`: kind, scope ID, candidate ordinal, query effective parameter
  count, candidate declared count, candidate effective count, head-property
  flag, candidate snapshot.
* `parameter`: kind, scope ID, candidate ordinal, remaining parameter count,
  `bydesc|type|subtype`, actual distinction flag, left mode/rank, right mode/rank,
  left formal snapshot, right formal snapshot, left nominal subtype snapshot,
  right nominal subtype snapshot.
* `end`: kind, scope ID, selected candidate ordinal or zero,
  `selected|not-found|invalid-input`, returned-symbol snapshot.

All snapshots use the eight-field common-symbol format above. Canonical S
identities close nominal comparisons in full output. Expression output preserves
the actual nominal distinction and copied hints; equal spellings cannot prove
that two native subtype pointers were identical.

The native routine subtracts implicit method instances before comparing arity.
It rejects the wrong property accessor by replacing the candidate effective
count with -1. Eligible parameters are compared backwards, first for BYDESC
mode/rank distinction, then full raw datatype, then nominal subtype identity.
Unknown BYDESC ranks do not establish a dimensional distinction. BYVAL versus
BYREF alone does not distinguish prototypes in this routine; a later prototype
validator can still reject the declaration. Early exits and selected matches
remain separate receipts.

`native-prototype-policy` carries the native METHOD, PROPERTY and PROPGET bits.
`native-prototype-counts` closes events, begins, ends, candidates, parameter
comparisons and open depth. Scalar-only frames are bounded to 1,024 nested scopes
and one million events. The observer returns the native predicate integer and
result pointer unchanged and does not repeat any matching operation.

### Qualified lookup to class-filter handoff

`native-qualified-filter-links` observes the actual
`symbLookupByNameAndClass` wrapper in full and expression output. Bindings output
marks it unavailable. `native-qualified-filter:<ordinal>` contains the completed
lookup ID, completed class-filter ID or zero, requested class and returned
eight-field symbol snapshot. `native-qualified-filter-count` closes each module.

An empty lookup skips the native class filter and has filter ID 0. A nonempty
lookup runs the existing filter; its beginning names the exact returned chain
head and its final result must equal the wrapper result. This includes an
unsuccessful filter over a nonempty chain. The receipt links actual attempts and
does not claim that every qualified lookup or filter used this wrapper.

The native wrapper captures completed attempt IDs immediately after each call.
The observer does not infer a join from names, source ranges or pointer reuse,
and it does not attach metadata to shared chain-pool/import nodes. Counters reset
per module; inactive/probe/preprocessor gates cannot reuse an earlier identity.

### Native procedure runtime state

Full models advertise `native-procedure-runtime-state`. Expression and bindings
models mark it unavailable because these relationships require canonical hidden
storage identities. `native-procedure-state:<ordinal>` is module-owned metadata
with thirteen tab-separated fields:

1. owner procedure S identity;
2. actual generated-action kind;
3. current ST, CFG and SRC identities;
4. saved-handler, saved-module-name, saved-function-name and handler-saved-flag
   S identities;
5. GOSUB context S identity;
6. `none|call-ret|setjmp` implementation;
7. handler-save temporary VAR and generated target LABEL identities.

Absent storage is zero. The collector copies initialized extension fields and
actual selected temporaries/targets; it does not retain native pointers. The
action kinds are `begin`, `handler-allocated`, `handler-save`, `module-name-save`,
`function-name-save`, `before-error-exit`, `after-error-exit`, `gosub-allocated`,
`gosub-direct`, `gosub-computed`, `gosub-return` and `gosub-exit`.

Local handler storage is procedure-owned even when an ON LOCAL ERROR statement
appears inside a lexical block. The generated save uses a previous-handler
temporary, an already-saved flag and a target label. Pre/post epilogue snapshots
retain the selected storage before native pointers are cleared. GOSUB receipts
retain the actual context variable and selected implementation. A generated
GOSUB exit does not imply that the context is deallocated during compilation.

These are construction/lowering receipts, not runtime execution events. In
particular, a conditional local-handler save may never execute. No receipt
assigns a precise exceptional target to every runtime error. The module's
`native-procedure-state-count` closes the dense stream, bounded to one million
observations. The reader checks procedure/storage/target classes, module
ownership, allocation/save transitions and before/after error cleanup.

### Committed parser tokens

Full models advertise `parser-consumed-tokens`. Expression and binding models
mark it unavailable. `consumed-token:<ordinal>` copies a lexer token when the
parser commits `lexSkipToken`, before the rotating lookahead slot is reused.
It does not request another token. Speculative probes, preprocessor evaluation,
preprocessor recursion and inactive scans are excluded. An EOF that the parser
does not consume is not invented as a consumed token.

The payload has 43 tab-separated fields:

| Positions | Contents |
| --- | --- |
| 0-4 | Native token ID/class, native raw dtype, datatype-slot flag, mapped wire dtype |
| 5-8 | Native length, `bytes|wide-units`, copied payload, preceding-space flag |
| 9-12 | ST, CFG, SRC, logical source filename |
| 13-17 | Logical start/end line/column and native physical flag |
| 18-20 | Actual macro expansion, replacement-unit offset and offset availability |
| 21-25 | Raw start/end line/column and original-input availability |
| 26-29 | Active union kind/value, identifier suffix availability and suffix character |
| 30-39 | Numeric availability, exact alphabetic suffix, original prefix/length/digits/dot/exponent/leading-zero observations, transported payload handle and macro units |
| 40-42 | String availability, native truncation flag, completed lookup ID |

The native dtype field is preserved separately because the lexer also stores
token/operator values in that slot. Only identifier, keyword, quirk, numeric and
string datatype slots receive a value under the selected semantic datatype ABI.
Other token classes have unavailable mapped datatype 2147483648. This does not
turn a lexer token into an AST expression or a reference binding.

Only the active `prdpos|hassuffix|hasesc` union is read. Numeric tokens retain
their initialized `numeric_suffix` and suffix-presence flag; their inactive
identifier `suffixchar` is not read. Nonapplicable fields carry explicit zero/
empty values and availability flags. Native wide text is eight uppercase hex
digits per code unit. Narrow payloads preserve exactly the native byte count,
including embedded zero bytes, without assuming a terminator.

The lookup ID is attached immediately after the actual lexer lookup and follows
normal token/lookahead copying. The collector does not modify a chain-pool node
or repeat lookup. Macro/source coordinates retain their native availability and
are not promoted to editable source ranges by this receipt.

`consumed-token-policy` carries the native token buffer limit and native WCHAR
dtype. `consumed-token-count` closes a module's dense stream. Payload copying
checks native buffer bounds and a one-million-token limit; token pointers never
survive a callback.

## Native EXTERN policy transitions

`extern-mangling-contexts` is available in full and expression models. Bindings
models mark it unavailable. Full contexts additionally require the
`language-policy parser-mangling` option, using the native `FB_MANGLING` values:
0 BASIC, 1 C, 2 Windows, 3 Windows-MS, 4 C++, 5 Pascal, 6 runtime library.
Pascal is an internal enumeration value; the current EXTERN grammar does not
accept a Pascal spelling. Mangling policy is part of the configuration cache
key, independently of the command-line and language-default structures.

Module properties `extern-mangling:<ordinal>` contain these tab-separated fields:

```text
begin|end construct previous-mode committed-mode entry-CTX committed-CTX
statement SRC spelling-present fallback-used spelling logical-file
start-line start-column end-line end-column physical
macro-invocation macro-start-unit macro-offset-valid
```

Columns are native zero-based lexer columns. The physical flag uses the
existing source eligibility check, including remaps and generated driver input.
The parser copies its selected string before consuming the literal. The
spelling is the native zero-terminated value used by the grammar, rather than
a reconstruction of the written token. Missing or unrecognized specifications
retain the actual C fallback and a separate fallback flag. Restoration is
recorded after the native assignment and before compound-stack storage is
released. Repeated identical modes retain distinct scope receipts while their
configuration identity can remain unchanged. A scope does not acquire an end
receipt merely because publication or error recovery ended the module.

Expression models have zero configuration IDs and retain explicit native modes.
This permits rejected source to preserve actual decisions under its ordinary
recovery marker. Full models retain their existing publication rule for source
errors. Macro and remapped points do not acquire editable physical ranges.
Policy does not imply an emitted or linker-resolved external symbol.

`extern-mangling-counts` contains event, begin, end and remaining-open counts,
including four zeros for modules without EXTERN scopes. The reader checks dense
ordinals, every native EXTERN construct, native closure membership, source and
configuration ownership, selected spelling/fallback agreement and restoration
order. Scope depth is bounded at 1024 and events at one million. Observation
does not repeat lexer queries, alter parser policy or retain native pointers.

## Native default type policy

`native-default-type-policy` advertises the actual DEF table in full and
expression models. Binding models mark it unavailable. The native table spans
ASCII 65 through 95, A through underscore, including punctuation after Z.
Lookup uppercases ASCII lowercase initials and uses a separate dialect fallback
outside that table. Initial table and fallback values are copied after native
symbol initialization. No lookup or parser callback is repeated.

Full contexts require `language-default def-type-65` through `def-type-95` and
`def-type-other`. Values use the selected semantic datatype ABI. A committed
range assignment invalidates the configuration cache only when an actual table
entry changes. Repeated identical directives retain separate event receipts
while their before/after context can remain the same.

The module property `native-default-type-initial` has 66 tab-separated fields:
the inclusive native first/last codes, 32 native dtype values and 32 mapped wire
dtype values. Each table contains 31 entries followed by the outside fallback.
`native-default-type:<ordinal>` has these 20 fields:

```text
raw-first raw-last effective-first effective-last native-dtype wire-dtype
changed entry-CTX committed-CTX statement SRC logical-file
start-line start-column end-line end-column physical
macro-invocation macro-start-unit macro-offset-valid
```

Raw bounds are the setter arguments after the parser's uppercase conversion,
before native clamping and reversal. ASC bounds are native unsigned integers;
negative direct setter arguments consequently clamp to underscore. Ordinary
source parsing supplies nonnegative character codes. The source point is the last token
consumed before the actual assignment. Its native columns are zero based;
physical eligibility uses the existing remap/generated-input check. Hidden
macro graphs have zero unavailable expansion links. Expression output has zero
configuration IDs but retains actual type values and range decisions, including
updates made on a recovering parser route. Inactive or forbidden declarations
that never invoke the setter have no range receipt. A QB DEF inside an uncalled
procedure still changes this compiler-wide parsing policy; it is not a claim
that the procedure executed.

`native-default-type-count` closes a dense module event sequence, including
zero. The collector bounds changes at one million and keeps no native pointers.
The reader checks every initial value, native/wire ABI agreement, actual clamp
and reversal rules, changed flags, before/after context values, source ownership,
macro availability and every context's table at its construction position.

## Native pragma history

`native-pragma-history` is available in full and expression output. Binding
output marks it unavailable. Dense module properties `native-pragma:<ordinal>`
retain actual preprocessor decisions. A scope starts when the native pragma
parser receives its initial spelling and ends on its actual return route.
No callback or constant expression is evaluated again to obtain these facts.

The first payload field is an event kind, followed by its scope ID:

```text
begin:    parent requested ST CTX SRC file SL SC EL EC physical MI unit valid
select:   index group option-code flags set|push|pop selected-name
unknown:  requested-option
push/pop: index depth-before depth-after accepted saved-or-returned-value
apply:    index requested-value setter-value effective-before effective-after entry-CTX committed-CTX
callback: index once|reserve
reserve:  asm|extern|symbol name accepted symbol-ID
end:      reason errors-before errors-after CTX
```

The native option indices are msbitfields, once, constness, reserve, gui,
private and profile. Callback options have flag 4. Scalar options have flags
27, preserving push/pop, assignment, preprocessing output and boolean policy.
PRIVATE is the inverse of the public-procedure default. CONSTNESS applies its
bit while retaining unrelated pedantic-check bits. GUI records the native
setter result, including a rejected scope change that leaves the value intact.

Stack outcomes and option applications are deliberately separate. An overflowing
push does not cancel the later assignment. An underflowing pop returns false,
which the caller still applies. Reservation actions preserve each native call:
an accepted ASM reservation can survive a later failed EXTERN reservation.
Full output identifies an accepted ordinary reserved symbol; reduced output
leaves its unavailable symbol ID zero. A callback record identifies invocation,
while its actions and the enclosing error counters describe the result.

Completion reasons are completed, unknown-option, disallowed-stack and
disallowed-assignment. Completed means the parser reached its ordinary end;
it does not imply that every stack or callback action succeeded. Missing closing
parentheses can follow an already committed assignment. Source points retain
native zero-based columns and the existing physical-source eligibility check.
Hidden macro graphs have zero unavailable expansion links. Expression models
retain zero configuration IDs without inventing full context snapshots.

`native-pragma-counts` closes event, begin, end and remaining-open counts plus
the native per-option stack limit, currently eight. Observation nesting is
bounded at 1024 and events at one million. Native pragma stacks reset with each
parser/module initialization. The reader validates nesting, vocabulary, actual
stack contents, applied values, configuration ownership, callback/reservation
order and mandatory action/count closure.

## Transient DATA payload interpretation

DATA construction uses one AST union differently for its container and leaves.
The container initializes `data.elmts`. Each stored item initializes `data.id`;
reading the other member would misinterpret an active payload. These temporary
nodes are consumed while building the descriptor initializer and do not become
new N records in the published graph.

The source DATA observer copies the selected item kind before consumption. Its
native AST tag is derivable without source-text guessing:

| Captured source kind | Transient AST tag |
| --- | ---: |
| string or QB raw byte field | ZSTR, 1 |
| number | CONST, 2 |
| wide-string | WSTR, 32768 |
| address | OFFSET, 65534 |
| final descriptor link | LINK, 65535 |

These AST tags differ from final runtime descriptor tags. Lowering replaces
string and numeric tags with their actual stored lengths; wide tags include
the native wide-string marker. The existing data-payload receipt preserves that
selected runtime tag separately. NULL, 0, belongs to lowered sentinel handling
and is not a source item category.

Each descriptor receipt copies `tree->data.elmts` after the native final link is
appended. Its cell count is therefore exactly the source group's item count
plus one. The independent reader exposes `data_ast_payloads[(module, group)]`
with derived item tags, the link tag and the captured container element count.
These values have no separate AST node identity or invented source range.

The nested procedure payload in `AST_NODE_BLOCK.proc` is initialized only for
native procedure nodes. Its `ismain` flag is retained in the existing
native-procedure-block receipt, independently of driver module roles. Ordinary
scope-block storage does not initialize that procedure-only member and is not
read as a procedure payload. `AST_NODE_PROC.decl_last` is the insertion cursor
used by `astAddUnscoped`; it is private construction state. Published declaration
order and final ordered roots describe the resulting program without exposing
that cursor or inventing a procedure N node.

## Startup list interpretation

The reader exposes `startup_registration_lists[(module, kind)]` as ordered
`(registration occurrence, procedure symbol, next occurrence)` tuples. Zero
terminates each constructor/destructor list. Entries come from actual native
tail-append receipts; repeated procedure symbols remain distinct occurrences.
Source priorities and backend placement are separate facts. These links do not
predict runtime loader ordering among equal priorities.

`static_cleanup_members[(module, parent procedure)]` contains the allocated
variable/wrapper pairs in native registration construction order. Allocation
membership is retained even when an unused private parent never emits a body.
The separate static-cleanup-body receipts describe bodies actually emitted.
Neither list membership nor a guarded registration path asserts that runtime
execution reached an atexit call.

## Conditional table interpretation

`conditional_states[branch]` interprets captured PPB/PPD decisions without
evaluating the condition again. It exposes source nesting depth, the stored
native truth and else-seen count, and explicit availability. Native `istrue`
is not simply the current branch's selected flag: after a true earlier branch,
an ELSEIF can evaluate true while remaining unselected and leaving the native
chain truth set. ELSE then inverts that stored truth and increments else-seen.

Parent-inactive directives are scanned by `ppSkip` without allocating native
conditional-table entries. Their source topology is preserved, but native
truth/count values are unavailable, not false/zero. Unfinished recovery decisions
also retain unavailable native values. Source depth is derived from source
parent relationships and is not claimed to be the native `PP_CTX.level` index.
That private active-table index differs from independently scanned inactive
nesting and does not need a public allocator identity.

`conditional_skipped_regions` exposes the captured PPS intervals. Coordinate
availability remains unchanged; generated or remapped source does not become
editable merely because an inactive region has an owning branch.

## Native evaluation contexts

Capability `native-evaluation-contexts` describes temporary lexer contexts
used by constant-expression callbacks and symbol queries. The BASIC observer
copies each input before the callback can reset its storage and records
the result before the context is popped. It does not call the evaluator,
the query resolver or a callback again. The capability is available with typed
expressions in full and expression output, and unavailable in bindings output.

Module K keys `native-evaluation:N` preserve native event order. A `begin`
contains the evaluation identity, enclosing evaluation identity, retired
query identity when replaying, purpose, statement/configuration/source
identities, native parent lexer kind, copied callback input, entry source
anchor and available loader MI identity. Evaluation IDs are local to their
module; a reused lexer slot receives a fresh identity. The parent lexer kind
distinguishes root, include and evaluation buffers. Compact output preserves
the evaluation receipts while keeping unavailable loader identities zero.

A query retry records an `end` with reason `replay` and no returned payload,
then a new `begin` referring to the retired context. It does not pretend that
the failed identifier interpretation produced the later type-query result.
An ordinary `end` records the actual result, callback error code and error
counts. `completed` means the native context reached its pop operation; its
error code can still be nonzero.

The parser can also report an error and return a folded node while the
callback error code remains zero. For example, `1 +` reports an expected
expression error but can leave the callback result `1`. The reader's
`native_error_observed` field combines a nonzero callback error with an
increase in the captured parser error count. It preserves the native result
and both original error channels. A false value describes those observations;
it does not certify every fact in a recovered module.

Input and result payloads distinguish byte strings from sequences of host
wide code units. Their copied lengths and code-unit widths are explicit.
The host width describes the callback buffer, independently of the selected
cross target's WCHAR layout. Byte strings preserve zero bytes; wide units
are preserved as units rather than silently normalized as Unicode text.
The entry anchor does not make the copied evaluation input an editable
physical source range.

The mandatory `native-evaluation-counts` key closes event, begin, end and
open-depth counts and declares the observer's bounded frame capacity. The
reader rejects unknown event/purpose/encoding values, mismatched lengths,
foreign owners, invented loader links, invalid nesting, orphaned replay and
missing closure. Native behavior and source/transport tests are recorded
separately from this contract; implementation alone is not a completion claim.

The original callback argument and a transformed lexer buffer are distinct
observations. Capability `native-evaluation-lexer-buffers` adds one `buffer`
event per context after native conversion and LF insertion, before parsing.
The buffer event contains the actual selected lexer union member's encoding,
length, host code-unit width and copied text. A Z callback can therefore retain
its byte argument and result while parsing a wide buffer. Replay copies the
newly prepared buffer again; it does not reuse a pointer into the retired one.
The reader requires a prepared buffer before a result or nested evaluation,
checks its end marker and rejects omitted buffers even when event totals are
repaired. Producers without this added capability retain the older explicit
unavailability.

These context/input/result receipts do not by themselves relate every
compile-time AST operation to its evaluation context. Those phase relationships
remain part of the open source/identity acceptance scope.

<!-- end of compiler-semantic-model.md -->
