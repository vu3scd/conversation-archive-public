# Signal implementation research: backup compatibility review

**Status:** Research findings plus a narrowly scoped parser/file-size hardening change; no cryptographic derivation or backup-format behaviour intentionally changed.
**Reviewed:** 18 December 2026
**Project:** Conversation Archive (independent macOS application)

## Executive summary

Signal's backup ecosystem contains distinct formats and workflows. Conversation Archive currently documents support for version 1 Signal Desktop local backup snapshots. Signal's public Signal-Message-Backup-Tests repository describes shared message-backup test files built around the newer backup protobuf model. These must not be treated as interchangeable inputs.

The safe next step is a format-specific compatibility test harness and validation of the existing v1 reader with sanitized/synthetic fixtures before attempting v2 support. Do not replace the current reader's cryptographic derivation based on assumptions drawn from the newer format.

## Repositories and files inspected

### Conversation Archive — https://github.com/vu3scd/conversation-archive-public

Reviewed README.md, docs/DEVELOPMENT.md, docs/TROUBLESHOOTING.md, Archive.swift, Proto.swift and Reader.swift.

The README describes two distinct import paths: direct import from a local Signal Desktop database (documented schema 1890, Keychain authorization and installed SQLCipher module), and import from a supported version 1 Signal Desktop backup snapshot using its recovery key and shared files directory. The development guide identifies Archive.swift as the backup decoder, attachment verifier and archive data-model implementation.

### Signal Desktop — https://github.com/signalapp/Signal-Desktop

Reviewed:
- ts/services/backups/crypto.preload.ts
- ts/services/backups/validator.preload.ts
- ts/services/backups/encoding.node.ts
- ts/services/backups/errors.std.ts
- ts/services/backups/util/localBackup.node.ts
- protos/Backups.proto
- protos/LocalBackup.proto

Verified observations:
- Backup cryptography is delegated to libsignal types such as AccountEntropyPool, BackupKey and MessageBackupKey.
- Backup validation is a separate operation. The validator calls libsignal's validation API with an input-stream factory and file size.
- The underlying validation API distinguishes hard failures from soft/unknown-field conditions.
- Backup export is stream-oriented and uses delimited protobuf frames, bounded buffering and explicit flush/padding behaviour.
- Desktop defines distinct error categories: unsupported version, retryable download failure, fatal processing failure and cancellation.
- Local backup metadata is a separate protobuf structure. Its comments specify an encrypted backup ID, 12-byte IV, AES-256-CTR and a dedicated metadata-key derivation context.
- Local backup storage separates timestamped snapshot directories from a shared files directory. Path-containment checks are used before pruning/deleting data.

### Signal Message Backup Tests — https://github.com/signalapp/Signal-Message-Backup-Tests

Reviewed README.md and src/main/proto/Backup.proto.

Verified observations:
- Signal provides shared test files for import/export round-trip validation.
- Each binary .binproto fixture has a human-readable .txtproto companion.
- Shared fixtures are deliberately unencrypted and uncompressed, avoiding the need to distribute a shared secret.
- Test cases are generated from protobuf definitions using a Kotlin DSL and permutations.
- The README describes comparing an imported-and-re-exported backup with the original using libsignal's comparator.
- The protobuf definition documents frame ordering: exactly one account-data frame first; referenced recipients/chats before frames that reference them; chat items in global rendering order; unset/unknown frame items should be skipped rather than causing import failure.

### libsignal — https://github.com/signalapp/libsignal

Reviewed doc/src/backups/README.md and rust/message-backup/src/key.rs.

Verified observations:
- An account entropy pool is used to derive a strongly typed BackupKey.
- MessageBackupKey is derived for message-backup encryption and contains distinct HMAC and AES key material.
- Bulk validation consumes an encrypted stream and verifies its MAC before and after parsing; the API takes a stream factory because it may consume the stream in two passes.
- Unknown fields are surfaced as soft errors for checking/logging rather than silently assumed understood.
- OnlineBackupValidator validates frames as a backup is produced, but does not test encryption/compression stages.
- ComparableBackup canonicalizes unencrypted backups to JSON for test comparisons. Signal explicitly says this representation is not stable and should not be persisted or parsed as an interchange format.

## Comparison with our current reader

The current Archive.swift implementation is a purpose-built reader for the version 1 local snapshot format documented by this application. It currently:
1. Normalizes and validates a 64-character recovery key.
2. Derives backup and local metadata keys using format-specific context strings.
3. Reads local metadata protobuf and checks metadata version 1.
4. Decrypts the backup ID from metadata.
5. Derives message-backup encryption/authentication material.
6. Authenticates and decrypts the main envelope, then inflates the gzip payload.
7. Checks backup-info version and iterates length-delimited protobuf frames.
8. Resolves recipient and chat references before creating message entries.
9. Extracts supported message content, receipts, call details and attachment references.
10. Resolves attachments from the shared files directory and verifies integrity during archive operations.

### Important compatibility boundary

The newer Backups.proto / shared Signal-Message-Backup-Tests model must be treated as a separate format until proven otherwise. The public app currently documents version 1 local backup snapshots. Do not feed v2 test fixtures to the v1 parser or change its key derivation based on newer libsignal documentation without an explicit versioned implementation and tests. Direct Signal Desktop database import is also separate from local backup parsing.

## Engineering lessons and proposed work

### P0 — Establish a versioned format boundary
- Make the supported local snapshot format/version explicit in code and diagnostics.
- Reject unsupported versions with a precise message identifying detected and supported versions.
- Keep direct database import, v1 local snapshot reading and any future v2 message-backup reader logically separate.

### P0 — Build a fixture-based regression suite
Added a standalone Swift regression runner at Tests/ProtoRegressionTests.swift, invoked with bash ./test.sh. It now contains 18 parser and bounded-file cases: valid varints/length-delimited/fixed-width fields, repeated fields, nested ChatItem revision records, nested StandardMessage reaction records, voice-message attachment flags, unknown varint field skipping, zero and out-of-range field numbers, truncated and overflowing varints, truncated length-delimited/fixed-width fields, unsupported wire types, exact file-size boundary, oversized files and negative limits. These tests compile Proto.swift directly, so they exercise the same parser and bounded-file helper used by the app. The earlier 14-case run passed; the two newly added nested-record cases still require a fresh successful CI run.

Further planned fixture coverage: valid minimal metadata and backup-info records; invalid metadata/backup-info versions; invalid IV, encrypted backup ID and envelope lengths; MAC/authentication failure and wrong recovery key; truncated gzip streams and decompression limits; unknown frame items and protobuf fields; out-of-order/missing recipient or chat references; missing/corrupt attachments; duplicate messages and repeated imports.

Use Signal's unencrypted v2 .binproto fixtures only in a separate v2 research/test target after implementing a v2 decoder. They are not fixtures for the existing v1 local-snapshot parser.

### P1 — Preserve message revisions and reactions

The current reader now extracts `ChatItem.revisions` (field 6) and `StandardMessage.reactions` (field 6) from the v1 local backup payload. Revisions are retained as timestamped text/attachment-count snapshots, ordered as supplied by Signal; reactions retain emoji, resolved author display name and timestamp. The Reader UI exposes both in expandable sections beneath the message. The parser tests now include synthetic nested protobuf records for both fields. Store merge logic also retains these optional fields when reconciling repeat imports instead of dropping them during Entry reconstruction. This does not yet import edit-history rows from the direct Signal Desktop database path; that SQL query still needs a separate schema-aware review.

### P1 — Deleted messages, stickers and voice/media

The existing backup reader already maps remote-deleted and admin-deleted message records to explicit timeline labels, and it has basic sticker/view-once/story attachment pointer handling. Do not replace a deletion tombstone with guessed content. Preserve the current merge safeguard that avoids overwriting previously archived content with a later deletion marker. Sticker pack metadata/rendering and voice-message presentation are not yet first-class archive features; media should remain exportable as verified attachments even when the UI cannot render its semantic type.

### P1 — Improve validation reporting
- Fatal format errors: malformed framing, invalid lengths and impossible structures.
- Authentication errors: wrong key or failed integrity/authentication check.
- Unsupported version: validly detected version not implemented by this build.
- Unknown/unsupported content: preserve or report where possible; do not silently label it fully imported.
- Recoverable media issues: missing media should not discard otherwise valid messages.

Use actionable, privacy-safe messages and diagnostic categories/codes. Never expose keys, message contents or contact information in logs.

### P1 — Review streaming, resource limits and path safety

Signal's current code uses stream-oriented processing and explicit buffering. Our reader has whole-file and decompression limits, but should be reviewed for peak memory use on large backups. A future change should stream where practical and retain strict compressed/uncompressed size limits. Treat media names as untrusted input and ensure resolved paths cannot escape the selected backup's shared files directory.

### P2 — Unknown-field and forward-compatibility policy

Our protobuf reader can skip supported wire encodings, but the application should distinguish parsed-with-unknown-fields from fully understood. Add counters/warnings to the import report where feasible. Do not fail a whole import merely because a frame explicitly permits an unset/unknown item to be skipped.

## Licensing and provenance

Conversation Archive currently identifies itself as MIT licensed. Signal Desktop and libsignal files reviewed here identify themselves as AGPL-3.0-only. Signal's public test repository has its own licence terms, which must be checked before redistributing fixtures or generated material.

This review records observations and design lessons; it does not copy Signal source code into Conversation Archive. Before reusing or adapting implementation, dependencies, generated files or fixtures, review the exact licence and obligations. Keep provenance and attribution clear.

## Source references
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/crypto.preload.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/validator.preload.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/encoding.node.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/errors.std.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/util/localBackup.node.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/protos/Backups.proto (ChatItem.revisions, StandardMessage.reactions, remoteDeletedMessage, stickerMessage and adminDeletedMessage definitions)
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/export.preload.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/import.preload.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/protos/LocalBackup.proto
- https://github.com/signalapp/Signal-Message-Backup-Tests
- https://github.com/signalapp/Signal-Message-Backup-Tests/blob/main/src/main/proto/Backup.proto
- https://github.com/signalapp/libsignal/blob/main/doc/src/backups/README.md
- https://github.com/signalapp/libsignal/blob/main/rust/message-backup/src/key.rs

## Review outcome

A narrowly scoped hardening change is included in Proto.swift: protobuf field numbers are validated before conversion to Int, and metadata, main-envelope and attachment file sizes are checked before loading. The production reader now preserves v1 message revisions and reactions in the archive model and displays them in the Reader UI. It also retains media-kind flags for voice messages, GIFs and borderless media, labels sticker/view-once attachments, and collects reactions from the other supported message variants. Deleted-message markers, stickers and view-once attachments were reviewed; existing tombstone and attachment handling is retained, with richer sticker/voice presentation still outstanding. The earlier 14-case parser suite passed with Swift 6.2.1 on Linux; four additional nested revision/reaction/voice/unknown-field cases have since been added but have not yet been confirmed by a successful CI run. GitHub Actions runs observed for this branch have been cancelled, and the universal macOS build and real v1 backup integration tests have not yet been run. Before merging, obtain a successful macOS CI run and test controlled v1 backups containing edits, reactions, deletion markers, stickers and voice messages. No cryptographic derivation or new backup-format support was added.