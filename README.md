<img src="docs/screenshots/logo.png" alt="Conversation Archive app icon" width="96">

# Conversation Archive

Conversation Archive is an offline macOS app for keeping a separate, encrypted archive of your Signal conversations. It can import chats, calls, read and view receipts, and available attachments. It reads your Signal data locally and keeps the archive in its own folder.

**Requires macOS 14 or later.** The universal app supports Intel and Apple Silicon.

## Download and install

Visit [GitHub Releases](https://github.com/vu3scd/conversation-archive-public/releases) for packaged builds. If you download an app ZIP, extract it and move **Conversation Archive.app** to **Applications**. The alpha build is ad hoc signed and is not notarized by Apple.

## Build from source

Run `bash ./test.sh` to execute the standalone protobuf and bounded-file regression tests. Run `./build.sh` on a Mac with the macOS command-line tools to build the universal app. Open the app from
`build/` or move it to Applications. The build script signs the app locally.

## Screenshots

| App sign-in | Touch ID | Archive unlock |
| --- | --- | --- |
| ![Application sign-in screen](docs/screenshots/app-sign-in.jpg) | ![macOS Touch ID prompt](docs/screenshots/touch-id.jpg) | ![Archive password prompt](docs/screenshots/unlock-archive.jpg) |
| Sign in before opening an archive. | Use Touch ID for app sign-in on a supported Mac. | Enter the archive password to open your conversations. |

## Requirements by workflow

| Workflow | What you need |
| --- | --- |
| Launch the app or open an existing archive | macOS 14 or later, and the archive password to open encrypted data. The app links to macOS system libraries. |
| Import directly from Signal Desktop | Signal Desktop installed in `/Applications`, a local database using **schema 1890**, Node.js, and macOS Keychain authorization. The Node.js architecture must match Signal’s installed SQLCipher module. Node.js is checked in `~/.local/bin`, `/opt/homebrew/bin`, and `/usr/local/bin`. |
| Import from a Signal Backup | A supported version 1 Signal Desktop backup snapshot and its Signal recovery key. Keep the shared `files` folder alongside the dated snapshot folders to make its attachments available. |
| Sign in with Touch ID | v0.6.0 or later, a compatible Mac, enrolled Touch ID, and Touch ID enabled in the application. |

## Import safety and recovery backups

Before every import, Conversation Archive now creates a separate recovery snapshot containing the encrypted `archive.db` and the archive's `Media` folder. Snapshots are stored under `ImportBackups/` inside the selected archive folder. If an import or its final database save fails, the app attempts to restore the pre-import database and media automatically. If the recovery snapshot cannot be created, the import is cancelled before archive data is changed.

These snapshots are retained after successful imports as well as failed imports. They can consume significant disk space, especially for archives with many attachments. Do not delete them until you have a separate verified backup. The recovery snapshots contain encrypted archive data and should still be treated as sensitive.

## Work in progress (not yet included in a published release)

The current research branch is evaluating additional Signal compatibility improvements. These changes are not part of the latest published app build and should not be treated as released functionality.

- Direct Signal Desktop import is being extended to retain message edit history and reactions, including historical attachment counts.
- The Verification Report is being extended with aggregate import coverage and skipped-record diagnostics.
- The v1 backup reader is being regression-tested for message revisions, reactions and media-kind metadata.
- Newer Signal message-backup v2 support is under separate design review. The v2 implementation plan explicitly keeps its cryptographic and framing path separate from the existing v1 reader.

See [Signal backup compatibility review](docs/SIGNAL_BACKUP_COMPATIBILITY_REVIEW.md) and [Signal v2 backup implementation plan](docs/SIGNAL_V2_BACKUP_IMPLEMENTATION_PLAN.md).

## Release history by version

### v0.6.0 · build 13

- Adds **application sign-in** before archive selection. The application password and archive password are separate credentials. When creating an archive, choose **Separate** or **Same as application**.
- Adds optional **Touch ID** for application sign-in. The archive password still decrypts the archive. Existing archives keep their current passwords.
- Moves **Open Archive**, **New Archive on Drive**, **Use Default Archive**, and both import commands into **File**. The **Conversation Archive** menu holds Touch ID and Sign Out. Help is in the **Help** menu.
- Adds independent password changes. Archive rotation verifies the re-encrypted database before replacing the existing file. A disposable archive test verified that messages and media reopen with the new password and that the old password is rejected.
- Provides a universal DMG and an application ZIP. Interactive application Keychain password rotation and Touch ID enrollment still need live verification.

### v0.5.1 · build 9

- Removes the automatic check for a Signal database at startup.
- Adds two explicit commands to **File**: **Import from Signal Desktop…** and **Import from Signal Backup…**. They become available after the archive is unlocked.
- Simplifies the archive lock screen and displays the version and build number.

### v0.5.0 · build 8

- Improves cross-source matching when the message text and links agree and one attachment list is an ordered subset of the other’s known hashes. A confirmed match preserves the larger attachment list.
- Repeat imports can recognize previously archived records. Mixing sources can still leave uncertain matches.

### v0.5.0 · build 7

- Introduces direct access to the encrypted Signal Desktop database after macOS Keychain approval, alongside the existing backup import.
- Imports conversations, messages, calls, available read states, and downloaded attachments. Detects repeat imports and reports overlapping records that it cannot safely merge.
- Reports which fields differ on uncertain matches and distinguishes existing, new, and resolved attachment issues in the verification report.
- Repairs an archive attachment reference when a verified local Signal file has the same plaintext hash and size.

### v0.4.0 · build 4

- Adds hover tips for the main controls and an interactive **Help → Conversation Archive Help** guide.
- Adds shortcuts from Help to common tasks, including import, search, verification, and external-drive use.
- Introduces the macOS app icon and © Sumit Chouhan attribution.

### v0.3.0 · build 3

- Displays timestamped read and view receipts when supplied by the Signal backup, including recipient details for group conversations.
- Adds individual, group, and Call Link history, plus a **Calls** timeline filter.
- Allows reimporting a backup to enrich existing records with available receipt or call details.

### v0.2.0 · build 2

- Adds attachment integrity verification and import reports for missing or damaged files.
- Supports creating, copying, reopening, and verifying encrypted archives on external drives.
- Repairs damaged stored attachments when reimporting a backup with a valid copy.

### v0.1.0 · build 1

- First offline macOS import of version 1 Signal Desktop backup snapshots into an independent encrypted archive.
- Adds conversation search, media previews, and attachment export.
- Detects repeated imports and can watch a backup folder while the archive is unlocked.

## Using the app

### Sign in and open an archive

1. In v0.6.0, create an application password on first launch, then sign in. The application’s password verifier is stored in macOS Keychain.
2. Choose **File → Open Archive…** or **File → New Archive on Drive…**. **File → Use Default Archive** selects the archive under `~/Library/Application Support/ConversationArchive`.
3. Enter the archive password. The conversation list opens after the archive decrypts.
4. On a supported Mac, sign in with the application password and choose **Conversation Archive → Enable Touch ID**. You can then use Touch ID for subsequent application sign-ins.

Choose **Conversation Archive → Change Application Password…** to change app sign-in. For an unlocked archive, use **File → Change Archive Password…**. Each change requires its current password. Changing one password does not change the other, even if they started out the same. Older archive copies still use the password they were created or last encrypted with.

### Import and verify

- **From Signal Desktop:** Quit Signal Desktop, unlock your archive, and choose **File → Import from Signal Desktop…**. Approve macOS Keychain access when asked. Signal is checked only after you choose this command in v0.5.1 and later.
- **From a backup:** Choose **File → Import from Signal Backup…**, select the backup folder or dated snapshot, and enter its Signal recovery key. Optional backup-folder watching runs while the archive is unlocked.
- **Review the result:** The verification report lists new records, previously archived records, uncertain matches, and attachment issues. **Archive Tools → Verify Stored Attachments** reruns the integrity check.

For ongoing imports, use **Signal Desktop**. If you import overlapping data from a backup, the app skips records it cannot match confidently. An attachment also needs an available, verifiable source file.

### Read messages, calls, and attachments

Search across conversations in the sidebar or search within the selected chat. Use **Calls** or **Files & links** to narrow the timeline. Available read and view times appear in the Mac’s current time zone. Signal may omit receipts or media from the source, so some entries will show unavailable information.

### Keep an external copy

Use **Archive Tools → Copy Archive to Drive…** from an unlocked archive. Keep the whole `ConversationArchive` folder together when moving it. To reopen the copy, choose **File → Open Archive…** and enter that copy’s password. Archive copies grow independently.

## Build and diagnose

Run `./build.sh` with the macOS command-line tools to build an ad hoc signed universal app in `build/`. The [development guide](docs/DEVELOPMENT.md) covers source layout, validation, and release publication. The [read-only media diagnostic](scripts/diagnose-archive-media.sh) reports aggregate attachment comparisons and prompts for any credentials locally.

## Troubleshooting

See [Troubleshooting and known issues](docs/TROUBLESHOOTING.md) for installation, sign-in, import errors, and attachment verification.

## Feedback

Use the [GitHub Issues](https://github.com/vu3scd/conversation-archive-public/issues/new/choose) to report a bug or suggest an improvement. Include the app version and build, macOS version, and steps to reproduce. Reports are public. Remove private messages, contact names, and credentials from any text or screenshots you share.

## License

Conversation Archive is licensed under the [MIT License](LICENSE).
