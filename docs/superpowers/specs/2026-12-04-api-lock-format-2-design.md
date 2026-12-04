# API lock format 2: a line format — design

**Date:** 2026-12-04. **Release:** 0.4.0 (with the request pipeline; independent of it, it may land first).

**Why:** `typed_openapi.lock` (M12) is the API snapshot of each client: the names it keeps and the facts `diff`, `generate` and `--locked` compare. In the Zeely pilot it is 93 KB for 10 operations; the whole `core-api` (832 operations) gives 3.6 MB and 43,000 lines. The owner wants it much smaller without losing what it does. The spec of the pilot is not in git, so the lock is the only record of the API that `diff` can classify (breaking, wire, additive) against: a lock of names only was rejected.

## Measured on the whole core-api (same content, different writing)

| Writing | Size | Lines | gzip |
|---|---|---|---|
| JSON, format 1 (today) | 3.61 MB | 43,388 | 377 KB |
| JSON, compact, shared enum values | 2.15 MB | 21,508 | 217 KB |
| YAML of the same content | 1.95 MB | 31,209 | 214 KB |
| **Line format, nested parameters, defaults left out** | **1.17 MB (−68%)** | 18,875 | 174 KB |

YAML saves the quotes and spends the bytes on indentation. The savings come from the content: implied kinds, defaults, facts that can be derived, enum value sets written once (885 inline enums, 370 distinct sets), one documentation hash per type. The pilot's lock goes from 93 KB to 29 KB.

## Approaches

| | Approach | Verdict |
|---|---|---|
| A | JSON format 2: same content rules, JSON syntax | 2.15 MB; standard syntax |
| B | YAML | Rejected: barely smaller than A, a second YAML dialect to keep stable |
| **C** | **A line format with the same content rules** | **Chosen by the owner**: the smallest, still one line per member |
| D | A lock of names only | Rejected: `diff` could not classify changes without the spec |

## The format

```text
typed_openapi lock 2
client core_api
model #/components/schemas/BaseErrorResponseDto BaseErrorResponseDto doc=e537e078773e
  code String?
  details "Map<String, JsonValue>?"
  message JsonValue required
enumeration #/components/schemas/Status Status values=a5f2d3d5385d kind=string
group group:pets PetsApi doc=5e9605e4a1e2
  listPets method=GET path=/pets responses="200 application/json" returns="Result<List<Pet>, Problem>"
    limit int? in=query style=form
values a5f2d3d5385d
  "available" available
  "sold" sold
```

- **First line** `typed_openapi lock 2`. Then a `client <name>` line per client, sorted by name; under it the client's types sorted by id, then its value tables sorted by hash.
- **Tokens** are separated by one space. A token is written bare when it is not empty and holds no whitespace, `"`, `=`, control, line-separator or bidirectional character; otherwise it is a JSON string with the escapes format 1 uses (`SnapshotJson._encode`). A fact is `key=value`, the value a token by the same rule. Lines end with `\n`, the file with one.
- **Type line** (no indent): `<kind> <id> <name>`, then `open` when `exhaustive` is false, `values=<hash>` for an enumeration, then the type's facts as `key=value`, sorted by key.
- **Member line** (2 spaces): `<id>`, then `name=` when the name differs from the id, `is=` when its kind differs from the kind the type implies (not `kind=`: a body has a fact named `kind`), `owner=` when the member has an owner but is not nested (see below), then the `type` fact as a bare positional token (a type that reads `required` is written quoted), the flag `required` when the fact is `true`, then the other facts sorted by key. `name`, `is` and `owner` are reserved: a fact with one of these keys is a `StateError` when writing (a bug of the snapshot builder).
- **Nested member** (4 spaces): a member whose id is `<owner id>/<local id>` (the parameters and body of a method) is written under its owner with the local id; its owner and its id are restored from the nesting. Siblings are sorted by local id.
- **Value table** (`values <hash>`, no indent): a line per value, `<JSON literal of the value> <name>`, 2 spaces, in id order. The hash is the first 12 hex digits of SHA-256 of the table's lines. Two different tables with one hash are a `StateError` (a bug, not input).

**What is left out and restored on reading:**

| Left out | Restored as |
|---|---|
| A member's kind | The kind its type implies: model and parts → field, enumeration → value, union → variant, status type → status case, event union → event, group → method, root → group field; a nested member → parameter |
| A member's name | Its local id |
| `required=false` on a field, parameter or body | `false` (these kinds always carry it; no other kind has it) |
| `json` of a field equal to its id | The id |
| `wire` of a parameter equal to its local id | The local id |
| `known`, `unknown` of an enumeration equal to `<name>Known`, `<name>Unknown` | Those names |
| The members of an enumeration | Its value table |

**Documentation:** the snapshot itself (not only the file) keeps one `doc` fact per type: the first 12 hex digits of SHA-256 over the type's own `doc` hash and the `doc` hashes of its members (`<member id>=<hash>`, sorted), absent when none has one. Members keep `deprecated`. `diff` then says "the documentation of X changed" instead of naming the member: accepted. `SnapshotBuilder` folds, and reading format 1 folds the same way, so a format 1 lock compares equal to a fresh snapshot of the same API.

## Reading format 1

A text whose first non-blank character is `{` is read as format 1 (the current decoder, kept for reading only) and folded. `generate` writes format 2 the next time it records a snapshot; `--locked` compares snapshots, not text, so an unchanged API passes with a format 1 lock. `diff --from/--to` reads either format. A generator before 0.4.0 cannot read format 2 (TOA835): the CHANGELOG says the team upgrades together.

## Constraints and code

- The property that keeps the rules honest: for every fixture's snapshot, `decode(encode(s))` equals `s` (all facts, kinds, owners, names), and a decoded format 1 lock of the same API equals the folded fresh snapshot.
- Deterministic text: the same snapshot gives the same bytes.
- A malformed format 2 text is a `FormatException` naming the line number, reported as TOA835 as today.
- CLAUDE.md size limits: the codec is split into the token rules, the writer, the reader, the defaults table both share, and the documentation fold. `SnapshotJson` is renamed `SnapshotText` (exported from the core; `ApiLockRun` and `ApiLock` use it).
- CHANGELOG (core and generator, `0.4.0 - Unreleased`): the format change under `### Output changes`; CLAUDE.md's `snapshot/` paragraph and the guides that describe the lock (`doc/generate_output.md`, `doc/cli.md`, `doc/automation.md`, `doc/troubleshooting.md`) updated.

## Left to the builder

- File and class names besides `SnapshotText`.
- Whether the format 1 reader stays in `snapshot_json.dart` or moves.
