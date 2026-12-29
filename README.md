# Music organizer

A fast, offline Android utility built with Flutter for cleaning up, deduplicating, and restructuring local music libraries—designed with Poweramp users in mind.

Features

Automatic Folder Restructuring: Reads audio metadata (Artist, Album, Title, Bitrate) and sorts tracks into a clean Artist/Album/ directory layout, with smart filename fallback parsing when tags are missing.

Smart Deduplication (Optimized): Groups files by byte size first and computes SHA-256 hashes only for potential exact matches, skipping unnecessary hashing across the rest of your library.

Quality Upgrade Preference: When duplicate songs are detected, automatically keeps the higher-quality copy (e.g., FLAC/ALAC/WAV over MP3, or higher bitrate/size).

Companion File Handling: Moves cover art, lyrics (.lrc), .nfo, .cue, and playlists along with their albums while avoiding duplicate companion files.

Junk & Empty Folder Cleanup: Removes incomplete download artifacts (.part, .ytdl, .tmp, customizable in Settings) and prunes leftover empty directories after organizing.

Preview Before Applying: Scans and displays counts for MOVE, ART/LRC, DUPES, and JUNK before making any changes to your files.

100% Offline & Private: No internet connection, no ads, no trackers, and no telemetry.

Installation

Go to the Actions tab (or Releases) in this repository and download the latest music-organizer-apk.

Extract the .zip archive to get app-release.apk.

Transfer the APK to your Android device and tap it to install (allow Install from unknown sources if prompted).

On first launch, tap Folder and grant All files access (MANAGE_EXTERNAL_STORAGE) when Android opens Settings, then return to the app and pick your music directory.

After applying changes, open Poweramp and run a library rescan to refresh your tracks.

Settings

Tap the tune/sliders icon in the top-right corner to configure:

Deduplicate tracks — Match exact hash and normalized title

Prefer higher quality — Keep lossless or higher-bitrate copies

Move companion files — Keep cover art, .lrc lyrics, and .nfo files with their albums

Clean incomplete junk — Remove .part, .ytdl, and .tmp files

Prune empty folders — Delete empty directories left behind after moving

Ignored folders & Junk extensions — Comma-separated custom lists

Building from Source

This project builds automatically using GitHub Actions (no local Flutter SDK required).

To trigger a build:

Open the Actions tab in GitHub.

Select Build APK and click Run workflow on main.

Download the generated music-organizer-apk artifact once the workflow completes.

Tech Stack

Flutter / Dart

audio_metadata_reader — Tag & bitrate extraction

file_picker — Directory selection

permission_handler — MANAGE_EXTERNAL_STORAGE handling

crypto — SHA-256 deduplication

Permissions Note

This app requests All files access (MANAGE_EXTERNAL_STORAGE) strictly to read, move, and delete audio files, companion assets (.lrc, album art), junk files, and empty directories directly within your chosen music folder. All operations run locally on your device.
