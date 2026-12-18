# Signal Backup v2: compatibility and implementation plan

**Status:** Research/design only. No v2 production decoder is included.
**Reviewed:** 18 December 2026
**Purpose:** Define a safe, independently testable path for adding newer Signal message backups without changing the existing v1 reader.

## Executive decision

Do not extend `SignalBackup.read(_:recovery:)` to accept the newer `Backups.proto` message-backup format. Keep v1 local snapshots and v2 message backups as separate import adapters, selected only after format detection and validation.

The newer format is not simply a new protobuf schema around the old v1 payload. It uses a different key hierarchy, typed backup keys, media-root key material, validation semantics, frame ordering rules, and stream-oriented encoding. Reusing v1 derivation strings, envelope parsing, or gzip assumptions would be unsafe.

## What the public Signal implementation establishes

### Message data and frame model

Signal's `Signal-Message-Backup-Tests` repository describes unencrypted, uncompressed `.binproto` test files paired with human-readable `.txtproto` companions. The tests are generated from protobuf definitions and intended for import/export round-trip comparison with libsignal's comparator.

The newer `Backup.proto` defines:
- `BackupInfo`, including a version, backup timestamp, media-root backup key and client-version metadata.
- Delimited `Frame` records, with exactly one `AccountData` frame first.
- Referenced recipients and chats that must appear before frames which reference them.
- `ChatItem` frames in global rendering order.
- Optional frame variants that importers are expected to skip when unset, rather than treating every unknown/absent item as a fatal parse error.
- Additional records such as sticker packs, ad-hoc calls, notification profiles, chat folders and favourite sticker lists.

These rules require a stateful frame importer, not the current v1 loop with field numbers changed.

### Key derivation and cryptographic validation

Signal Desktop's public implementation obtains an account entropy pool, derives a typed `BackupKey`, derives an account-specific backup ID, and constructs a `MessageBackupKey` from the backup key and backup ID. The key type exposes distinct cryptographic material for message backup processing.

Signal Desktop delegates backup validation to libsignal's `validate` API. The validator receives:
- The derived message backup key.
- A backup purpose.
- An input-stream factory.
- The encrypted file size.

The input-stream factory is significant: validation may consume the input more than once. Signal also uses libsignal's online validator while producing frames. Unknown/soft errors are distinguishable from hard validation failures.

Media is a separate cryptographic domain. Signal derives media encryption key material from a media-root key and a media identifier; thumbnail transit material is derived separately. Do not assume that message encryption keys can decrypt media blobs.

### Encoding and resource management

Signal's current encoder uses delimited protobuf frames, stream-oriented processing, gzip, explicit flush boundaries and padding. It buffers with a configured high-water mark rather than constructing an unbounded in-memory representation of the entire export.

The public test fixtures intentionally omit encryption and gzip so they can be shared without distributing secrets. They are schema/semantic fixtures, not end-to-end cryptographic fixtures.

## Proposed architecture inside Conversation Archive

Keep three independent paths:

1. **Signal Desktop SQLCipher import** — reads the local desktop database using the installed Signal SQLCipher module after Keychain authorization.
2. **Signal v1 local snapshot import** — retains the current `metadata` + `main` + shared `files` implementation and its existing recovery-key derivation.
3. **Signal v2 message-backup import** — a new adapter with its own format detection, key provider, stream validator, frame decoder, media decryptor and diagnostics.

Suggested boundaries:

- `SignalBackupV1`: current v1 parser, renamed only as a separate refactor after regression fixtures are in place.
- `SignalBackupV2`: v2 orchestration and import lifecycle.
- `SignalBackupV2Crypto`: adapter to a supported, reviewed libsignal API. No copied or reimplemented cryptographic derivation.
- `SignalBackupV2FrameDecoder`: delimited protobuf parsing and stateful reference resolution.
- `SignalBackupV2Media`: media-root key handling, media identifiers, authenticated decryption, integrity checks and safe staging.
- `SignalBackupDiagnostics`: structured outcomes shared by all importers.

Do not let the v2 adapter mutate the v1 parser's constants, key derivation, compression or framing rules.

## Format detection and failure policy

Format detection must be based on validated structural evidence, not a filename extension alone.

- If a selected file/folder matches v1 metadata framing, route to the v1 reader.
- If a file matches the v2 header/framing expected by the new adapter, route to v2 validation.
- If evidence is ambiguous, stop and ask the user to select the intended backup artifact; do not try several decryption algorithms against the same input.
- If a recognised format version is not supported, report detected and supported versions.
- Authentication/MAC failure is not a recoverable parsing warning.
- Unknown optional frame variants and unknown protobuf fields should be counted and reported. Follow the format's explicit skip rules.
- Missing or damaged media should not erase otherwise valid message records; record a media issue and retain the message metadata.
- Never silently label a partially understood backup as a complete import.

## Implementation sequence

### Phase 1 — Fixture harness
- Create a separate v2 test target.
- Use upstream unencrypted `.binproto` fixtures and their `.txtproto` companions for frame and semantic tests.
- Do not copy upstream fixtures into the MIT repository until their exact licence and redistribution terms have been reviewed.
- Keep a pinned upstream revision and fixture manifest in test documentation.
- Test account-frame ordering, recipient/chat references, chat-item ordering, optional/unset frames, unknown fields, malformed delimited lengths and truncated streams.
- Compare canonicalised import/export semantics using the official comparator where licensing and dependency integration permit.

### Phase 2 — Crypto bridge proof of concept
- Select a supported libsignal binding and pin an exact compatible release.
- Review AGPL-3.0-only obligations and distribution implications before embedding or redistributing it.
- Define a narrow interface that accepts key material only from the user-authorised credential flow and streams bytes; it must never log keys or plaintext message content.
- Verify backup purpose, key derivation, backup ID, MAC/authentication and size handling against controlled test material.
- Add negative tests for wrong key, wrong ACI, wrong purpose, tampered bytes and truncated input.
- Do not use the app's existing v1 PBKDF2/AES envelope helpers for v2.

### Phase 3 — Frame decoder and archive mapping
- Decode `BackupInfo` separately from delimited frames.
- Enforce frame-size and total-uncompressed-size limits before allocation.
- Track recipient and chat IDs and reject or diagnose unresolved references.
- Enforce account-data first-frame and global chat-item ordering constraints.
- Preserve supported message, reaction, revision, poll, sticker, call and chat-update semantics.
- Count skipped optional frames and unknown fields in the import report.
- Keep message IDs and source aliases stable across repeat imports.

### Phase 4 — Media pipeline
- Derive media keys only through the reviewed libsignal interface.
- Authenticate media before accepting plaintext.
- Enforce per-file and aggregate size limits.
- Stage media in a private temporary directory; validate file type and path containment.
- Preserve missing/corrupt media diagnostics without dropping valid message text.
- Verify copied archive media independently after import.

### Phase 5 — Release gate
- Pass all upstream semantic fixtures supported by the declared version.
- Pass malformed-input, tamper, wrong-key, wrong-account, resource-limit and path-traversal tests.
- Demonstrate repeat-import idempotence and cross-source merge safety.
- Verify the macOS universal build and app signing path.
- Update README with exact supported v2 version and known limitations only after end-to-end validation.
- Do not advertise v2 support based solely on parsing plaintext test fixtures.

## Diagnostic contract

Every importer should return structured, privacy-safe counts:
- Records read, imported, skipped and unresolved.
- Unknown/unsupported fields and frame variants.
- Revisions and reactions retained.
- Attachments discovered, verified, missing, corrupt and skipped.
- Authentication and validation outcome.
- Detected format and version.

Diagnostics must not include recovery keys, backup keys, media keys, plaintext messages, phone numbers, service IDs, contact names, or raw database rows.

## Source references

- Signal message-backup test fixture format: https://github.com/signalapp/Signal-Message-Backup-Tests
- Signal backup protobuf: https://github.com/signalapp/Signal-Message-Backup-Tests/blob/main/src/main/proto/Backup.proto
- Signal Desktop key derivation: https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/crypto.preload.ts
- Signal Desktop validation adapter: https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/validator.preload.ts
- Signal Desktop stream encoding: https://github.com/signalapp/Signal-Desktop/blob/main/ts/services/backups/encoding.node.ts
- libsignal backup API and key model: https://github.com/signalapp/libsignal/blob/main/doc/src/backups/README.md
- libsignal message-backup key implementation: https://github.com/signalapp/libsignal/blob/main/rust/message-backup/src/key.rs

## Current limitation

This document is an implementation plan, not a claim of v2 support. The v1 reader remains the only supported Signal backup snapshot decoder. The direct SQLCipher importer is a separate local-database workflow.
