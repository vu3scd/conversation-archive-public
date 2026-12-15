# Troubleshooting and known issues

This guide covers the public v0.6.0 alpha (build 13). Check the version and build in the app before reporting a problem.

## Install and open

| What you see | What to check |
| --- | --- |
| macOS blocks the app or reports an unidentified developer | The public ZIP is ad hoc signed and the app is not notarized. Download from the [official release](https://github.com/vu3scd/conversation-archive-public/releases/tag/v0.6.0). Extract the ZIP and move the app to Applications. If macOS still blocks it, report the exact warning and macOS version. |
| No DMG under Assets | The public alpha ships as a ZIP. DMG creation failed in the publishing environment. |
| The app will not launch or closes on startup | Confirm macOS 14 or later, then note the exact error, macOS version, and whether the Mac is Intel or Apple silicon. The ZIP contains both architectures. |

## Sign in and unlock

- **Import is disabled or archive commands are unavailable.** Sign in to Conversation Archive first. Use **File** to open or create an archive and unlock it. Both import commands become available after the archive unlocks.
- **The archive password is rejected after app sign-in.** App sign-in and archive unlock use separate credentials, even if you chose the same password when creating the archive. Use the password for the archive copy you opened.
- **Touch ID is unavailable or enrollment changed.** Sign in with the application password. On a supported Mac with Touch ID enrolled, check the Touch ID option in the **Conversation Archive** menu.
- **The app cannot read its sign-in settings in Keychain.** Use **Retry Keychain Access** if offered and record the error code if it persists.
- **A password change fails.** Use **Conversation Archive → Change Application Password…** for sign-in and **File → Change Archive Password…** for the unlocked archive. Each requires its current password. Archive password changes verify the replacement database before applying it. Each external archive copy keeps its own password.

## Import from Signal

| What you see | What to check |
| --- | --- |
| The app says Signal Desktop is active | Quit Signal Desktop with **Cmd+Q** and retry after it has exited. |
| Direct import asks for Node.js | Check that Node.js is available in `~/.local/bin`, `/opt/homebrew/bin`, or `/usr/local/bin` and that its architecture matches Signal’s installed SQLCipher module. Import uses Signal’s installed module. The separate Homebrew SQLCipher install used in early diagnostics is unnecessary for this workflow. |
| macOS asks for the login Keychain password | Approve the request in the macOS dialog. This is the login Keychain credential, which is separate from the app password, archive password, and Signal backup recovery key. If macOS rejects it, stop and resolve Keychain access before retrying. |
| Could not open the Signal snapshot | Check that Signal Desktop is installed in `/Applications`, fully quit, and uses the supported database schema (1890 for build 13). Report the Signal Desktop version and the exact message if it persists. |
| Backup import fails or media is unavailable | Select a supported version 1 Signal Desktop backup snapshot and use its recovery key. Keep the shared `files` folder beside the dated snapshot folders. |

## Read Archive Verification

- **Previously archived** counts records recognized during import. A repeat run can add zero new messages.
- **Skipped because the match was uncertain** means imported records resemble existing records but differ in message text, attachment count, or both. The importer leaves those records unresolved to avoid merging different messages. Use direct Signal Desktop import for regular updates. A fresh archive can help isolate cross-source matching, but overlapping imports can reproduce the same differences.
- **Missing from the archive** means the archive has a reference without a usable stored file. The separate **Signal Desktop attachment check** reports what was available from Signal. A locally verified file can repair an archive reference when the importer can establish a match. A missing, unreadable, or unverifiable local file can leave the issue open.
- **New and resolved issues** compare the current verification report with the previous report. Existing missing references can reappear on subsequent runs. Use **Archive Tools → Verify Stored Attachments** to check again after a repair or import.

## Fixes and open limitations

| Issue | Status |
| --- | --- |
| Automatic Signal database check at startup | Replaced by explicit desktop and backup import commands in **File**, starting in v0.5.1. |
| Archive options cluttered the entry screen | File menu holds archive actions in v0.6.0. The app sign-in screen and archive unlock screen are separate. |
| Verification gave little detail about skipped matches and missing attachments | v0.5.0 builds added field-level mismatch reporting, attachment verification and repair, and comparison with the previous report. Cross-source mismatches and unavailable attachments remain possible. |
| GitHub release publishing failed or the download was hard to find | The public build 13 ZIP is published and the README links to Releases. GitHub CLI network access failed in the original publishing session, so the release was published in the browser. GitHub labels the alpha as **Pre-release**. |
| Touch ID and password changes need coverage on other Macs | Open alpha test areas. Report what worked as well as what failed. |

## Report a problem

Use the [public alpha feedback tracker](https://github.com/vu3scd/conversation-archive-alpha-feedback/issues/new/choose). Include the app version and build, macOS version, Mac architecture, Signal Desktop version for import issues, import source, steps to reproduce, and the exact error text. For verification issues, describe the affected category and whether it changed after a repeat import.

Keep chats, contact names, attachments, archive files, passwords, recovery keys, and unredacted screenshots out of public reports. Share sensitive details with Sumit privately if needed.
