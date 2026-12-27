# Product

<!-- impeccable:product-schema 1 -->

> Status: drafted from the v2.0 brief and the two source specs without an interview.
> Lines marked (inferred) have not been confirmed by the owner.

## Platform

macos

Native macOS only, Apple silicon only. Windows and Linux are dropped in v2.0. Minimum OS version is an open decision (inferred recommendation: macOS 26).

## Stack

Swift 6 for everything, including the trainer (confirmed by the owner 2026-11-24). SwiftUI for windows, AppKit for the floating bar and popups. The v1 Rust and gpui code stays on the `v1.0` branch.

## Users

People who write a lot on a Mac and would rather speak: messages, email, prompts to AI tools, notes, code comments. They are mid-task in another app when they use Glide, so their attention is on the text field they are filling, not on Glide.

## Product Purpose

Hold a key, speak, release, and the text appears where the cursor is. Glide runs speech recognition on the Mac and gets better at one person's names and jargon by learning from the corrections they make after dictating. Success is a falling edit rate: fewer dictations that need fixing.

## Positioning

Dictation that learns you, on your Mac. Corrections update a personal dictionary at once and help train a local speech profile. Recognition and cleanup run on the Mac, and audio and text stay there unless the user turns something on. A Ghenti account is optional. It allows encrypted sync, sharing meeting transcripts and sharing dictations for training. Crash reports and usage statistics are off until turned on and never carry dictated text.

## Operating Context

- A small bar floats at a screen edge at all times and becomes a live waveform while recording. It must never take keyboard focus from the app being typed in.
- A main window holds history, the dictionary and what Glide has learned. Settings is a page in it, in three tabs, with the cleanup model, microphone and shortcuts first. The account sits bottom left of the sidebar.
- First run needs Microphone and Accessibility permission and a roughly 650 MB model download.

## Capabilities and Constraints

- Push-to-talk on a global hotkey, fn unless the user picks another; double-tap latches hands-free; Escape cancels. Every shortcut can be changed.
- Reads the focused text field through Accessibility for context; never reads or dictates into password fields.
- Sends paste to the original app and checks for the dictated text in the same field for up to four seconds. In fields that hide their text, Glide can only check for a clipboard read. It restores the previous clipboard unless the user copied something else.
- Watches the field after insertion and stores the whole word-level diff of every edit, however large (confirmed). Each changed span is labelled on its own, by listening to the recording again when one is kept; only misheard spans train the recognizer.
- Recognizer: Fluid Speech Pro (a Parakeet TDT 0.6B v3 post-train by FluidVoice) on Core ML (confirmed 2026-11-25; replaced stock Parakeet v3). Glide checks the speech profile against held-out corrections and untouched dictations. The rewriter uses its shipped weights.
- Cached dictation audio is sensitive: encrypted at rest, retention-capped, with a clear-all control. Meeting recordings are not covered yet: they are plain files only this user can read, kept until the meeting is deleted.
- Source specs: "Voice Dictation Overlay: Clean-Room Functional Spec" and "Self-improving local dictation: STT models and on-device personalization".
- Undecided: whether meeting recordings are encrypted or expire; minimum macOS version; whether cloud recognizers return as an option; whether command mode ships before the edit model.

## Brand Commitments

- Name: Glide. Publisher: Ghenti Labs.
- v1 identity: a lowercase g drawn from waveform pills, on a gradient app icon with alternate colors. The v2.0 mark is Caret: three voice bars meeting a text caret (confirmed). Tint is still open.
- v2.0 moves from v1's brutalist look to a clean, native Mac interface. All assets, sounds, colors and wording are Glide's own.
- No taglines or parenthetical asides in user-facing copy.

## Evidence on Hand

- v1 assets on the `v1.0` branch: `assets/logo/glide-logo.svg`, `assets/icons/AppIcon-*.png`, `assets/screenshots/`.
- No usage data, testimonials or benchmarks on Glide's own audio yet. Do not invent any.

## Product Principles

1. Out of the way. The bar and every popup yield to the app the user is typing in.
2. Local by default. Nothing leaves the Mac unless the user turns it on.
3. Learning is visible and reversible. Every learned word can be undone; every adapter can be rolled back.
4. Leave good text alone. When unsure, paste what was said.

## Accessibility & Inclusion

Honor Reduce Motion, Reduce Transparency and Increase Contrast. Every bar state has a non-color cue. VoiceOver labels on the bar and popups. Sound cues respect a mute setting.
