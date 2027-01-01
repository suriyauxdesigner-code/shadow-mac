# Installing Shadow

Shadow is a private work memory for your Mac: meeting notes without a bot, the promises you make,
and the decisions your team takes, with the quote that proves each one. Everything stays on your Mac.

## Install

1. Open the latest release: https://github.com/suriyauxdesigner-code/shadow-mac/releases/latest
2. Download **Shadow.dmg**, open it, and drag **Shadow** into **Applications**.
3. Open Shadow from Applications. The first time, macOS may say it can't check the app, because
   Shadow isn't from the App Store. Go to **System Settings → Privacy & Security**, scroll down and
   click **Open Anyway**. You only do this once.
4. Shadow reopens itself once to sign itself with a key made on your Mac. This lets permissions
   survive updates, so you allow each one only once.
5. Answer the three welcome questions (your name, what you work on, which features to turn on).
6. Allow permissions from the **Finish setting up** card on Today, when you need them:
   - **Microphone**: your side of meetings and dictation.
   - **Screen & System Audio Recording**: the other people in a call (no video unless you ask).
   - **Accessibility**: typing dictation into other apps.
   - **Calendar** (optional, read-only): only if you turned on the Calendar link.

The local AI sets itself up in the background (about 3 GB, one time). You can use Shadow meanwhile.

## What Shadow does and doesn't do

- No accounts. Shadow doesn't connect to Google, Microsoft, Slack or any company system.
- No bot joins your calls. Shadow asks before it records, and you can paste a consent line in the chat.
- Audio, notes, documents and decisions stay in one folder on your Mac
  (Settings → Privacy & data shows what's stored and where).
- You can delete old recordings automatically (Settings → Privacy & data → Delete recordings after).
- Floating windows are hidden from screen shares by default.
- The only things downloaded are Shadow updates (from this GitHub page, checked against GitHub's
  checksum before installing) and the one-time AI, speech and search models.

Check your company's rules on recording meetings and on installing apps before you use it at work.

## Updates

Shadow checks for updates by itself. When one is ready, click **Update** in the menu bar or in
Settings → Updates. Your data is kept.

## New laptop

Install Shadow the same way, then in Settings → Privacy & data → Restore, choose the folder you exported.

## Remove Shadow

Quit Shadow, drag it from Applications to the Bin, and delete
`~/Library/Application Support/Shadow` to remove all of its data.

## How builds work

Every push to `main` builds the app on GitHub Actions and publishes a new release with Shadow.dmg.
Only code is in this repository; nobody's data is.
