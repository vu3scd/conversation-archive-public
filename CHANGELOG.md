# Changelog

## v0.6.0 (build 13 prerelease)

- Add local application sign-in before showing archive actions, with optional Touch ID on supported Macs.
- Keep the archive password separate and permit choosing the same password for a new archive.
- Put Open Archive and New Archive on Drive in File and remove their duplicate buttons from the archive screen. Sign-in actions are in the Conversation Archive menu and help is in Help.

- Change the application password and archive password independently from the menu bar. Archive re-encryption is verified before replacing the encrypted database.

- Package the universal app as a drag-to-Applications DMG and a ZIP. Both packages use ad hoc signing.

## v0.5.1

- Start with the archive lock screen. Check for Signal Desktop only when the user selects its import command.
- Offer both Signal import sources in the File menu after unlocking the archive.
- Simplify the lock screen and keep the build version visible.

## v0.5.0 (development preview)

- Show both Signal import sources and check for a local Signal Desktop database on startup.
- Ask before accessing the macOS Keychain, then import conversations, messages, call history and available attachments from Signal Desktop schema 1890.
- Match overlapping backup and Desktop records during import and report uncertain matches.
- Build 6 reports why matches were skipped, what local Signal media could be read, and how attachment issues changed since the previous report.

- Build 7 identifies which fields differ in unresolved matches and repairs archive attachment references using verified Signal Desktop files with the same hash and size.

- Build 8 recognizes matching messages when one source has an ordered subset of the other’s known attachment hashes and both sources have identical nonempty text and links.

## v0.4.0

- Hover help for the main controls.
- Interactive Help menu with shortcuts for import, search, verification and external drives.
- New app icon and © Sumit Chouhan attribution.

## v0.3.0

- Outgoing read and view receipts with timestamps when present in the Signal backup.
- Individual, group and Call Link records, plus a Calls filter.
- Reimport existing snapshots to fill in backed-up receipt and call details.

## v0.2.0

- Attachment integrity checks and import reports, including missing or damaged items.
- Create, copy and reopen encrypted archives on an external drive.
- Repair damaged stored attachments by reimporting a valid source.

## v0.1.0

- Offline import of Signal Desktop backup snapshots into an independent encrypted archive.
- Searchable conversations, media previews and file export.
- Duplicate detection and optional automatic import while unlocked.
