# Development guide

Conversation Archive is a native SwiftUI app targeting macOS 14 or later. It builds as one universal app for Apple silicon and Intel. Install the macOS command-line tools to compile it.

## Code map

| Path | Responsibility |
| --- | --- |
| `Reader.swift` | SwiftUI windows, archive controls, Help, conversation display and media previews |
| `Archive.swift` | Signal backup decoding, attachment verification and archive data models |
| `Store.swift` | Encrypted database, cumulative imports, reports and external-drive copies |
| `Assets/` | Original logo and the bundled macOS icon |
| `Info.plist` | Bundle identity, version and copyright |
| `build.sh` | Universal macOS build and ad hoc signing |
| `CHANGELOG.md` | User-visible changes by version |

## Day-to-day development

1. Start a short-lived branch from `main` for each change.
2. Build locally with `./build.sh`. Open `build/Conversation Archive.app`.
3. With a synthetic backup, check import and reimport, unlock after relaunch, and exercise any workflow you changed. For UI changes, check menus and shortcuts in both locked and unlocked states.
4. Verify import recovery: confirm a pre-import snapshot is created under `ImportBackups/`, confirm a backup failure aborts before mutation, and inject a controlled failure after media staging to verify both `archive.db` and `Media` are restored. Confirm successful imports retain their recovery snapshots.
4. Review the diff before merging. Keep real Signal backups, decrypted exports, archives and recovery material outside the repository.

## Release checklist

1. Update `CFBundleShortVersionString` and increment `CFBundleVersion` in `Info.plist`. Add the user-visible changes to the changelog.
2. Build the exact release commit. Verify the version, both binary architectures and the signature. Package the app ZIP from that build.
3. Tag the release commit as `vMAJOR.MINOR.PATCH`. Treat published tags as fixed. Use a new patch tag for fixes.
4. Push `main` and the tag, then create the GitHub Release for that tag with the matching ZIP. A Git tag identifies the source commit. A GitHub Release adds the notes and download.
5. Verify that Releases shows the intended tag, notes and downloadable ZIP.

## v0.5.0 import design

The archive accepts a common import batch. The existing Signal backup reader
creates batches from a backup folder and recovery key, including when watching
a folder. The direct reader will create batches from a consistent encrypted
Signal Desktop snapshot after macOS authorizes Keychain access. Neither path
should require a new archive, and direct import must avoid writing to Signal's
live database or creating a plaintext database file.

The existing backup IDs include a namespace derived from the backup ID.
Desktop conversation and message IDs cannot be substituted for those IDs.
Before merging between sources, resolve the account, conversation and author
to verified shared identities. Match by those identities and the exact sent
timestamp. Use content and attachment metadata to resolve collisions and
record confirmed source IDs as aliases of the retained archive entry. Keep
ambiguous records unresolved and report them. Preserve existing archive IDs
and keep timestamped receipts and verified attachments when a source has
more information about an existing message.

Start with Signal Desktop schema 1890, verified against Signal Desktop 8.37.0
on the development Mac. Confirm receipt timestamp semantics before displaying
a Desktop timestamp as a read time. Missing local attachments should be
reported without preventing the import of their messages.

Verify a backup-only upgrade, backup followed by overlapping Desktop history,
the reverse order, and repeated imports. Check both distinct message counts
and enrichment of calls, receipts and attachments. Post-quantum export is
outside the v0.5.0 import work.


## Local validation and publication

Use direct Desktop import for regular updates. When testing both sources, check
how the app handles overlapping messages and missing or unverifiable media.

Run `scripts/diagnose-archive-media.sh <archive-folder> <backup-snapshot-folder>`
for a read-only comparison. Enter passwords only at the local prompts. The
diagnostic prints aggregate counts.

## Feedback and triage

Use [GitHub Issues](https://github.com/vu3scd/conversation-archive-public/issues/new/choose) in this repository for bug reports and feedback. Reports are public. Keep private data out of reports and request sanitized reproduction steps when needed.

Review new issues and comments. Confirm reproducible bugs, link the fix, and ask the reporter to retest on the next build as needed.
