# Installing Shadow

1. Open the latest release: https://github.com/suriyauxdesigner-code/shadow-mac/releases/latest
2. Download **Shadow.dmg**, open it, and drag **Shadow** into **Applications**.
3. First open only: open Shadow from Applications. If macOS says it can't check the app, go to
   **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
4. Shadow sets up its local AI by itself (the Ollama engine and the qwen3:8b model, about 5 GB, one time).
   A card in the bottom-right corner shows progress. You can keep using notes and tasks meanwhile.

After setup the AI runs fully on this Mac. Your documents, notes and tasks never leave it.

## New laptop
Install Shadow the same way, then in Settings → Backup & data, restore the backup folder you exported.

## How builds work
Every push to `main` builds the app on GitHub Actions and publishes a new release with Shadow.dmg.
