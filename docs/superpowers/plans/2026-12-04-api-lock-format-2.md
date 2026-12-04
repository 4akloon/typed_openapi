# API lock format 2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `typed_openapi.lock` is written in a line format that holds the same API snapshot in about a third of the bytes, and format 1 locks are still read.

**Architecture:** The snapshot model keeps one documentation hash per type (folded in `SnapshotBuilder`). A new codec `SnapshotText` writes and reads format 2 from four small collaborators: the token rules, the defaults both directions share, the enum value tables, and a format 1 reader kept for old files. `ApiLock`, `ApiLockRun` and the core's exports switch from `SnapshotJson` to `SnapshotText`.

**Tech Stack:** Dart 3.10, `package:crypto` (already a dependency of the core), `package:test`.

**Spec:** `docs/superpowers/specs/2026-12-04-api-lock-format-2-design.md`

## Global Constraints

- Start from `main` after the 0.3.2 patch is merged (`docs/superpowers/plans/2026-12-04-client-0.3.2-patch.md`); this plan does not depend on the pipeline plan.
- The snapshot round trip is the contract: for every fixture, `decode(encode(s))` equals `s` in every name, kind, owner, `exhaustive` and fact.
- Deterministic text: the same snapshot gives the same bytes; lines end with `\n`, the file with one.
- A malformed format 2 text is a `FormatException` whose message names the line number; `ApiLock` reports it as TOA835.
- Reserved member keys `name`, `is`, `owner`: a fact with one of these keys is a `StateError` when writing.
- CLAUDE.md code rules: files in `lib/` up to 300 lines, methods up to 40, at most 5 parameters, no top-level functions, a doc comment on every public member, Conventional Commits.
- Release 0.4.0: CHANGELOG entries go under `## 0.4.0 - Unreleased`.

## Review Focus

1. An enum value or a field name that holds a space, `=`, `"`, a line separator or a bidirectional control (the hostile fixtures): it round-trips and the file holds no raw control. Task 2 and Task 4 test it.
2. A format 1 lock committed by 0.3.x: `generate` and `--locked` treat it as the same API, with no spurious documentation changes. Task 5 tests it.
3. A hand-edited format 2 lock with a broken line (unclosed quote, unknown kind, a member before any type): TOA835 names the line, `generate` writes nothing. Task 4 and Task 5 test it.
4. Two enums with the same values but different value names (an `x-enum-varnames` on one of them): they must get two tables, not share one. Task 3 tests it.
5. A Dart type that reads `required` or holds a space (`Map<String, JsonValue>?`): it stays the member's type and does not become the flag. Task 2 and Task 4 test it.

---

### Task 1: One documentation hash per type

**Files:**
- Create: `packages/typed_openapi_core/lib/src/snapshot/snapshot_docs.dart`
- Modify: `packages/typed_openapi_core/lib/src/snapshot/snapshot_builder.dart` (`build` folds every type)
- Test: `packages/typed_openapi_core/test/snapshot/snapshot_docs_test.dart`; update `test/snapshot/snapshot_builder_test.dart`, `test/diff/*` where a member `doc` fact was expected

**Interfaces:**
- Produces: `final class SnapshotDocs { const SnapshotDocs(); SnapshotType fold(SnapshotType type); }`. The type's `doc` fact becomes `SnapshotIdentities.doc([if (typeDoc != null) 'type=$typeDoc', for each member id in sorted order whose facts have a doc: '$id=$doc'])`, or no `doc` when that is null. Every member loses its `doc` fact; `deprecated` and the other facts stay. Folding a folded type gives the same type.

- [ ] **Step 1: Write the failing tests** in `snapshot_docs_test.dart` (build types by hand):
  - `'a member doc moves into the type doc'`: a model with `doc: 'aaa'` and a member `x` with `doc: 'bbb'` gives no member `doc` and a type `doc` equal to `SnapshotIdentities.doc(['type=aaa', 'x=bbb'])`.
  - `'a type with no documentation has no doc fact'`.
  - `'a changed member doc changes the type doc'`.
  - `'deprecated stays on the member'`.
  - `'folding twice changes nothing'`.
  - In `snapshot_builder_test.dart`, `'a declaration is keyed by its spec location'` keeps its expected facts (Pet's `status` has no doc). Add `'no member of any fixture type keeps a doc fact'` over `petstore.yaml`.
- [ ] **Step 2: Run the tests and see them fail.** `cd packages/typed_openapi_core && dart test test/snapshot`. Expected: FAIL, `SnapshotDocs` is undefined.
- [ ] **Step 3: Implement `SnapshotDocs.fold`** and call it on every type in `SnapshotBuilder.build`.
- [ ] **Step 4: Run the core tests.** `dart test`. A diff test that expected a member's "the documentation changed" now gets it at the type: update its expectation to the type-level change (category `docs` is unchanged). Expected: PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_core): one documentation hash per type in the API snapshot`.

### Task 2: Lock tokens

**Files:**
- Create: `packages/typed_openapi_core/lib/src/snapshot/lock_tokens.dart`
- Test: `packages/typed_openapi_core/test/snapshot/lock_tokens_test.dart`

**Interfaces:**
- Produces:
  - `final class LockToken { const LockToken(this.value, {this.key, this.isQuoted = false}); final String? key; final String value; final bool isQuoted; }`. `key` is set for `key=value`; `isQuoted` says the value was written as a JSON string.
  - `final class LockTokens { const LockTokens(); String write(String value); String fact(String key, String value); List<LockToken> split(String line, int lineNumber); }`.
  - `write` writes the value bare when it is not empty and holds no whitespace, `"`, `=` or character of the unsafe set (U+0000–U+001F, U+007F–U+009F, U+061C, U+200E, U+200F, U+2028, U+2029, U+202A–U+202E, U+2066–U+2069). Otherwise it writes a JSON string with those characters escaped as `\uXXXX`, the escaping `SnapshotJson._encode` does today; move it here as `static String quote(String value)`.
  - `fact` writes `key=` followed by `write(value)`.
  - `split` reads a line (no indentation) back into tokens. An unclosed or invalid JSON string, or two spaces in a row, throws `FormatException('line $lineNumber: ...')`.

- [ ] **Step 1: Write the failing tests:**
  - `'a plain word is written bare'`: `write('Pet')` is `Pet`, `write('#/components/schemas/Pet')` is bare.
  - `'a value with a space, a quote or an equals sign is quoted'`: `write('Map<String, JsonValue>?')` is `'"Map<String, JsonValue>?"'`, and `write('a=b')` starts with `"`.
  - `'an empty value is quoted'`.
  - `'a line separator and a bidirectional control are escaped'`: `write('a b')` contains `\\u2028`; `write('‮')` contains `\\u202e`.
  - `'split reads back what write wrote'`: for each of `['Pet', 'a b', 'a=b', '"', '', 'a b', '‮', 'required', 'é']`, `split('${t.write(v)} ${t.fact('k', v)}', 1)` gives a positional token with that value, then a token with key `k` and that value.
  - `'a quoted token keeps isQuoted'`: `split('"required"', 1).single.isQuoted` is true; `split('required', 1).single.isQuoted` is false.
  - `'an unclosed quote names the line'`: `split('"abc', 7)` throws a `FormatException` whose message contains `line 7`.
- [ ] **Step 2: Run them and see them fail.** `dart test test/snapshot/lock_tokens_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement `LockTokens`.** `split` walks the line by character. A token that starts with `"` (or a value after `key=` that starts with `"`) runs to its closing unescaped quote and is decoded with `jsonDecode`. A token is a `key=value` when an unquoted `=` appears after a non-empty bare key.
- [ ] **Step 4: Run the tests.** Expected: PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_core): tokens of the line format of the API lock`.

### Task 3: Defaults and enum value tables

**Files:**
- Create: `packages/typed_openapi_core/lib/src/snapshot/snapshot_defaults.dart`
- Create: `packages/typed_openapi_core/lib/src/snapshot/value_tables.dart`
- Test: `packages/typed_openapi_core/test/snapshot/snapshot_defaults_test.dart`, `test/snapshot/value_tables_test.dart`

**Interfaces:**
- Consumes: `LockTokens.write` and `LockTokens.fact` (Task 2), for `ValueTables.lineOf`.
- Produces:
  - `final class SnapshotDefaults { const SnapshotDefaults(); MemberKind impliedKind(TypeKind owner, {required bool isNested}); Map<String, String> strippedFacts(SnapshotMember member, String localId); Map<String, String> restoredFacts(MemberKind kind, Map<String, String> facts, String localId); Map<String, String> strippedTypeFacts(SnapshotType type); Map<String, String> restoredTypeFacts(TypeKind kind, String name, Map<String, String> facts); static const reservedKeys = {'name', 'is', 'owner'}; }`.
  - Implied kinds: model and parts → field, enumeration → value, union → variant, statusType → statusCase, eventUnion → event, group → method, root → groupField. With `isNested` → parameter.
  - Stripped member facts: `required` when `'false'` on a field, parameter or body; `json` when equal to `localId` on a field; `wire` when equal to `localId` on a parameter. Restoring adds each back for those kinds (`required: 'false'` when absent).
  - Stripped type facts: `known` equal to `'${name}Known'` and `unknown` equal to `'${name}Unknown'` on an enumeration (restored the same way). A union's `unknown` is kept as it is.
  - `final class ValueTables { ValueTables(); String add(Map<String, SnapshotMember> values); Map<String, Map<String, SnapshotMember>> get tables; static String lineOf(String id, SnapshotMember value); }`.
  - `add` returns the hash: the first 12 hex digits of SHA-256 of the table's lines joined by `\n`. A line is `lineOf`: the value id written raw (it is already JSON), a space, `LockTokens().write(name)`, then the member's facts as `fact` tokens sorted by key. A second, different table with the same hash throws `StateError`.
  - `tables` is sorted by hash.

- [ ] **Step 1: Write the failing tests:**
  - `'stripping then restoring a fixture member gives its facts back'`: for every member of every type of `petstore.yaml`, `wire.yaml` and `everything.yaml` (`snapshotOfFixture`), restoring the stripped facts with the member's kind and local id (the id after `'${owner}/'` for a member with an owner, else the id) equals the facts.
  - `'a field with its JSON key as id and required false keeps only its type'`: the stripped facts of `SnapshotMember('code', .field, facts: {'json': 'code', 'required': 'false', 'type': 'String?'})` with local id `code` are `{'type': 'String?'}`.
  - `'an enum keeps known and unknown only when they differ from the default names'`.
  - `'a nested member is a parameter by default'`: `impliedKind(TypeKind.group, isNested: true)` is `MemberKind.parameter`.
  - `'two enums with the same values share a table'`: `add` twice with equal maps gives one hash and one table.
  - `'the same values with different names get two tables'`: values `{'"a"': SnapshotMember('a', .value)}` and `{'"a"': SnapshotMember('first', .value)}` give two hashes.
- [ ] **Step 2: Run them and see them fail.** `dart test test/snapshot/snapshot_defaults_test.dart test/snapshot/value_tables_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement both classes.** No class reads text: they only map facts and members.
- [ ] **Step 4: Run the tests.** Expected: PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_core): defaults and value tables of API lock format 2`.

### Task 4: `SnapshotText`, the format 2 writer and reader

**Files:**
- Create: `packages/typed_openapi_core/lib/src/snapshot/snapshot_text.dart` (the facade: `encode`, `decode`, format detection)
- Create: `packages/typed_openapi_core/lib/src/snapshot/lock_writer.dart`
- Create: `packages/typed_openapi_core/lib/src/snapshot/lock_reader.dart`
- Test: `packages/typed_openapi_core/test/snapshot/snapshot_text_test.dart`; `test/helpers/snapshot_dump.dart` (`Map<String, Object?> dumpSnapshot(ApiSnapshot s)`: every type with name, kind, exhaustive, sorted facts and members with name, kind, owner and sorted facts), so a round trip compares structures, not text

**Interfaces:**
- Consumes: `LockTokens`, `LockToken` (Task 2), `SnapshotDefaults`, `ValueTables` (Task 3).
- Produces: `final class SnapshotText { const SnapshotText(); static const version = 2; String encode(Map<String, ApiSnapshot> clients); Map<String, ApiSnapshot> decode(String text); }`. In this task `decode` reads format 2 only; Task 5 adds format 1.
- The text, exactly as the spec's "The format" section says:
  - The first line is `typed_openapi lock 2`.
  - `client <name>` lines, sorted by name.
  - Type lines `<kind> <id> <name> [open] [values=<hash>] [facts]`.
  - Member lines indented 2 spaces: `<id> [name=] [is=] [owner=] [<type>] [required] [facts]`.
  - Nested members indented 4 spaces under their owner (a member whose id is `'$owner/$local'`), written with the local id.
  - After a client's types, its `values <hash>` blocks, each value line indented 2 spaces.
  - A member's `type` fact is positional and written quoted when it reads `required`.

- [ ] **Step 1: Write the failing tests:**
  - `'every fixture round-trips'`: for each `*.yaml` under `typed_openapi_test_support/lib/fixtures` that is not an `.overrides.yaml` (list the directory of `Fixtures.path('petstore.yaml')`), `dumpSnapshot(text.decode(text.encode({'c': s}))['c']!)` equals `dumpSnapshot(s)`. Both `union` modes for `everything.yaml`.
  - `'the same snapshot gives the same bytes'`.
  - `'the file starts with the format line and ends with one newline'`.
  - `'a model member with only a type is one short line'`: the text of a model `BaseErrorResponseDto` with member `details` (type `Map<String, JsonValue>?`, `json: details`, `required: false`) contains the line `  details "Map<String, JsonValue>?"`.
  - `'a parameter is nested under its method'`: the line after petstore's `listPets` member line starts with `    limit `, and no line of the text holds `owner=`.
  - `'an enum points at a shared table'`: two enums with equal values give one `values` block.
  - `'a member whose type reads required keeps it as its type'`: a field with `type: 'required'` round-trips with `required: 'false'`.
  - `'a reserved fact key is a StateError'`: a member with a fact `owner` throws `StateError` on `encode`.
  - `'hostile names round-trip and leave no raw control in the text'`: `hostile.yaml` and `events_hostile.yaml` round-trip, and the text matches none of U+2028, U+2029 or U+202A–U+202E.
  - `'a broken line names its number'`: `decode` of a valid text with line 3 replaced by `model "unclosed` throws a `FormatException` containing `line 3`. The same for a member line before any type, an unknown kind, a `values=` hash with no table, and a text that is neither format.
- [ ] **Step 2: Run them and see them fail.** `dart test test/snapshot/snapshot_text_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement `LockWriter` and `LockReader`** (each one class) and `SnapshotText`. The writer walks clients, types, members, then value tables. The reader is a line loop with the current client, type and owner. It counts indentation as 0, 2 or 4 spaces (anything else is a `FormatException`) and rebuilds `SnapshotType`s with `SnapshotDefaults` and the tables, which it reads in a first pass over the client's lines.
- [ ] **Step 4: Run the tests.** Expected: PASS.
- [ ] **Step 5: Commit.** `feat(typed_openapi_core): API lock format 2, a line format`.

### Task 5: Read format 1, switch the lock over

**Files:**
- Modify: `packages/typed_openapi_core/lib/src/snapshot/snapshot_json.dart` → rename to `lock_format1.dart`, class `LockFormat1` with only `Map<String, ApiSnapshot> decode(String text)`. Its result passes through `SnapshotDocs.fold`. `encode` and `_encode` go: the escaping moved to `LockTokens.quote`.
- Modify: `snapshot_text.dart` (`decode`: a text whose first non-blank character is `{` goes to `LockFormat1`), `api_lock.dart:24-41` (uses `SnapshotText`; the TOA835 text says `is not an API lock: ${e.message}`), `packages/typed_openapi_core/lib/typed_openapi_core.dart:173` (export `SnapshotText` instead of `SnapshotJson`), `packages/typed_openapi/lib/src/cli/api_lock_run.dart:99-100` (compare with `SnapshotText`)
- Test: move `test/snapshot/snapshot_json_test.dart` to `test/snapshot/lock_format1_test.dart` (decode-only cases). Update `test/ir/inline_enum_sites_test.dart:192`, `packages/typed_openapi/test/cli/generate_lock_test.dart:76,102,109` and any other `SnapshotJson` user.

**Interfaces:**
- Consumes: `SnapshotDocs` (Task 1), `SnapshotText` (Task 4).
- Produces: `SnapshotText.decode` reads formats 1 and 2. `LockFormat1` is internal (not exported).

- [ ] **Step 1: Write the failing tests:**
  - In `lock_format1_test.dart`, `'a format 1 lock reads as the folded snapshot of the same API'`: the format 1 text of `petstore.yaml`, written by a test helper that keeps the old encoder's layout (copy the old `encode` into `test/helpers/format1_text.dart` before deleting it), decoded with `SnapshotText`, dumps equal to `dumpSnapshot(snapshotOfFixture('petstore.yaml'))`.
  - In `generate_lock_test.dart`:
    - `'generate rewrites a format 1 lock as format 2'`: write a format 1 lock of the same API, run `generate`; the lock starts with `typed_openapi lock 2` and the run reports no API change.
    - `'--locked passes with a format 1 lock of the same API and writes nothing'`.
    - `'a broken format 2 lock is TOA835 naming the line'`: the report contains `line ` and the exit code is 1.
- [ ] **Step 2: Run them and see them fail.** `dart test` in `packages/typed_openapi_core` and in `packages/typed_openapi`. Expected: FAIL.
- [ ] **Step 3: Implement** the rename, the detection, the fold of format 1, and the switch of `ApiLock`, `ApiLockRun` and the export.
- [ ] **Step 4: Run everything.** From the repo root: `dart analyze packages` (prints `No issues found!`); `dart test` in core, `typed_openapi` and `typed_openapi_tool`; `dart format lib test` in the core and `dart format lib test bin` in the generator (a second run changes 0 files); `cd packages/typed_openapi_tool && dart run bin/docs.dart check`. Expected: all green.
- [ ] **Step 5: Commit.** `feat(typed_openapi_core): read API lock format 1, write format 2`.

### Task 6: Docs, CHANGELOGs, and the measurement

**Files:**
- Modify: the CHANGELOGs of `typed_openapi_core` and `typed_openapi`, under `## 0.4.0 - Unreleased`. Create that section, with version 0.4.0 in the four lockstep pubspecs, the other two CHANGELOGs and the version strings the generator prints (`grep -rn "0\.3\.2" packages --include=*.dart` outside goldens), when this plan lands before the pipeline plan's version task. Generator, `### Output changes`: `typed_openapi.lock` is written in format 2, a line format about a third of the size; format 1 is read and rewritten by the next `generate`; one documentation hash per type, so `diff` names the type whose documentation changed; generators before 0.4.0 cannot read format 2, upgrade the team together. Core, `### Changed`: `SnapshotJson` is replaced by `SnapshotText`.
- Modify: `CLAUDE.md`: the `snapshot/` paragraph (`SnapshotText`, format 2, `LockFormat1` reading, `SnapshotDocs`, `SnapshotDefaults`, `ValueTables`, `LockTokens`); the core export list (`SnapshotText` instead of `SnapshotJson`); `SnapshotBuilder` folds documentation.
- Modify: the guides that describe the lock: `packages/typed_openapi/doc/generate_output.md`, `doc/cli.md`, `doc/automation.md`, `doc/troubleshooting.md` (a text that says the lock is JSON, and the TOA835 hint for an old generator meeting a format 2 lock).
- Modify: this plan's Ledger below.

- [ ] **Step 1: Write the docs and CHANGELOG entries** listed above.
- [ ] **Step 2: Measure.** Build the generator, run `generate` on a copy of a format 1 lock of the largest fixture (`everything.yaml`), and record the sizes of both formats in the Ledger. If the owner's pilot is at hand, record its lock too (93 KB before; the spec predicts about 29 KB).
- [ ] **Step 3: Run the checks of Task 5 Step 4 again,** plus `cd packages/typed_openapi_tool && dart test test/docs` (the relative links of the guides). Expected: all green.
- [ ] **Step 4: Commit.** `docs: API lock format 2`.

## Ledger

| Lock | Format 1 | Format 2 |
|---|---|---|
| `everything.yaml` fixture | 12,823 bytes | 3,915 bytes (114 lines) |
| Zeely pilot (10 operations) | 93 KB | not re-measured (spec predicts about 29 KB) |
| Whole core-api (spec measurement, simulated) | 3.61 MB | 1.17 MB |
