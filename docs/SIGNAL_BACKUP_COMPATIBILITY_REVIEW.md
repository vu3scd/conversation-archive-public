# Signal implementation research: backup compatibility review

**Status:** Research findings plus a narrowly scoped parser/file-size hardening change; no cryptographic derivation or backup-format behaviour intentionally changed.
**Reviewed:** 18 December 2026
**Project:** Conversation Archive (independent macOS application)

## Executive summary

Signal's backup ecosystem contains distinct formats and workflows. Conversation Archive currently documents support for version 1 Signal Desktop local backup snapshots. Signal's public Signal-Message-Backup-Tests repository describes shared message-backup test files built around the newer backup protobuf model. These must not be treated as interchangeable inputs.

The safe next step is a format-specific compatibility test harness and validation of the existing v1 reader with sanitized/synthetic fixtures before attempting v2 support. Do not replace the current reader's cryptographic derivation based on assumptions drawn from the newer format.

## Repositories and files inspected

### Conversation Archive — https://github.com/vu3scd/conversation-archive-public

Reviewed README.md, docs/DEVELOPMENT.md, docs/TROUBLESHOOTING.md, Archive.swift, Proto.swift, Store.swift, Reader.swift, SignalDesktopImport.swift and DesktopImportMetadata.swift.

The README describes two distinct import paths: direct import from a local Signal Desktop database (documented schema 1890, Keychain authorization and installed SQLCipher module), and import from a supported version 1 Signal Desktop backup snapshot using its recovery key and shared files directory. The development guide identifies Archive.swift as the backup decoder, attachment verifier and archive data-model implementation. The research branch now also has a schema-1890 direct-import change for edit history, reaction rows and attachment references indexed by edit-history revision.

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
Added a standalone Swift regression runner at Tests/ProtoRegressionTests.swift, invoked with bash ./test.sh. It now contains 18 parser and bounded-file cases: valid varints/length-delimited/fixed-width fields, repeated fields, nested ChatItem revision records, nested StandardMessage reaction records, voice-message attachment flags, unknown varint field skipping, zero and out-of-range field numbers, truncated and overflowing varints, truncated length-delimited/fixed-width fields, unsupported wire types, exact file-size boundary, oversized files and negative limits. These tests compile Proto.swift directly, so they exercise the same parser and bounded-file helper used by the app. All 18 cases passed locally with Swift 6.2.1 on Linux after the four nested-record, voice-flag and unknown-field cases were added. GitHub Actions remains cancelled, so the latest branch has not yet produced a successful CI result.

Further planned fixture coverage: valid minimal metadata and backup-info records; invalid metadata/backup-info versions; invalid IV, encrypted backup ID and envelope lengths; MAC/authentication failure and wrong recovery key; truncated gzip streams and decompression limits; unknown frame items and protobuf fields; out-of-order/missing recipient or chat references; missing/corrupt attachments; duplicate messages and repeated imports.

Use Signal's unencrypted v2 .binproto fixtures only in a separate v2 research/test target after implementing a v2 decoder. They are not fixtures for the existing v1 local-snapshot parser.

### P1 — Preserve message revisions and reactions

The backup reader extracts `ChatItem.revisions` (field 6) and reactions from the supported message variants in the v1 local backup payload. Revisions are retained as timestamped text/attachment-count snapshots; reactions retain emoji, resolved author display name and optional timestamp. The Reader UI exposes both in expandable sections. Store merge logic retains these fields during repeat imports. The direct Signal Desktop importer now also reads the `editHistory` JSON property from `messages.json`, counts historical attachment rows using `message_attachments.editHistoryIndex`, and imports reaction rows from the `reactions` table using `messageId`, `emoji`, `fromId` and `timestamp`. Historical attachment rows are counted for their revision rather than incorrectly mixed into the current message's attachment list. These SQL fields were checked against Signal Desktop's current `DATABASE_SCHEMA.md`, `model-types.std.ts`, `Server.node.ts` and `hydration.std.ts`. A pure Foundation helper and five regression tests cover revision order/timestamps/attachment counts, invalid history timestamps, reaction author mapping, unresolved authors and invalid reaction rows. The five metadata tests passed locally with Swift 6.2.1 on Linux; live schema-1890 database fixtures are still required.

### P1 — Deleted messages, stickers and voice/media

The backup reader maps remote/admin deletion markers to explicit timeline labels, retains sticker and view-once attachment pointers, and records voice/GIF/borderless attachment flags. Reactions are collected from standard, contact, sticker, view-once, story-reply and poll message variants. The Reader identifies voice messages with a waveform icon and labels sticker/view-once attachments. Full sticker-pack rendering and in-app audio playback remain future enhancements. Do not replace a deletion tombstone with guessed content; preserve the merge safeguard against later deletion markers overwriting previously archived content.

### P0 — Protect the archive before every import

`Store.merge` now creates a durable pre-import recovery snapshot under `ImportBackups/<timestamp>-<UUID>/` while holding the archive lock. The snapshot contains the encrypted `archive.db`, the complete `Media` directory (or an empty directory when no media exists), and a small `BACKUP-INFO.txt` marker. Snapshot creation is staged and moved into place only when complete; failure aborts the import before archive mutation. If any subsequent import step or the final atomic database save throws, the importer restores the pre-import database and media from that snapshot. The snapshot is deliberately retained after success and after rollback. If rollback itself fails, a distinct error tells the user that the preserved snapshot must not be deleted. This is implemented but still requires macOS fault-injection tests, including failure during media restoration and insufficient disk space.

### P1 — Improve validation reporting

The direct Signal Desktop import now records aggregate coverage counts for messages returned/imported, edit-history revisions, reactions, standalone call records, message types intentionally outside the current import scope, and messages skipped because their conversation reference could not be resolved. These appear in the Verification Report alongside the existing attachment availability/verification counts. The import mapping is factored into `DesktopImportMetadata.swift` with a separate Foundation-only regression suite.

Still required across all importers: distinguish fatal framing errors, authentication errors, unsupported versions, unknown/unsupported content, unresolved references and recoverable media failures. Do not silently label partially understood input as completely imported. Keep diagnostics aggregate and privacy-safe; never expose keys, plaintext messages, phone numbers, service IDs, contact names or raw database rows.

### P1 — Review streaming, resource limits and path safety

Signal's current code uses stream-oriented processing and explicit buffering. Our reader has whole-file and decompression limits, but should be reviewed for peak memory use on large backups. A future change should stream where practical and retain strict compressed/uncompressed size limits. Treat media names as untrusted input and ensure resolved paths cannot escape the selected backup's shared files directory.

### P2 — Unknown-field and forward-compatibility policy

The generic protobuf reader skips supported wire encodings, but it is not schema-aware and therefore cannot currently count which field numbers are unknown for a particular message type. A future schema-aware v1/v2 decoder should distinguish parsed-with-unknown-fields from fully understood. Do not fail a whole import merely because a frame explicitly permits an unset/unknown item to be skipped. The v2-specific format boundary and implementation plan are documented separately in `docs/SIGNAL_V2_BACKUP_IMPLEMENTATION_PLAN.md`.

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
- https://github.com/signalapp/Signal-Desktop/blob/main/DATABASE_SCHEMA.md
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/model-types.std.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/sql/Server.node.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/ts/sql/hydration.std.ts
- https://github.com/signalapp/Signal-Desktop/blob/main/protos/LocalBackup.proto
- https://github.com/signalapp/Signal-Message-Backup-Tests
- https://github.com/signalapp/Signal-Message-Backup-Tests/blob/main/src/main/proto/Backup.proto
- https://github.com/signalapp/libsignal/blob/main/doc/src/backups/README.md
- https://github.com/signalapp/libsignal/blob/main/rust/message-backup/src/key.rs

## Review outcome

A narrowly scoped hardening change is included in Proto.swift: protobuf field numbers are validated before conversion to Int, and metadata, main-envelope and attachment file sizes are checked before loading. The production backup reader preserves message revisions and reactions, media-kind flags and deletion tombstones. The direct SQLCipher importer now reads message edit history, historical attachment counts and reaction rows from the schema-1890 database, with separate pure-Foundation mapping tests. The Verification Report displays aggregate direct-import coverage and attachment diagnostics. All 18 protobuf/parser and bounded-file regression cases and all five pure Foundation desktop metadata tests passed locally with Swift 6.2.1 on Linux. GitHub Actions jobs on this branch have repeatedly been cancelled, so there is still no successful CI validation for the latest branch state. The universal macOS build and live Signal Desktop database/v1 backup integration tests remain unverified. Before merging, obtain successful test and build runs and test controlled fixtures containing edits, reactions, deletion markers, stickers, voice messages, missing media and unresolved references. No v2 production decoder or new cryptographic derivation was added.