<h1>
  <img src="docs/icon.png" width="88" alt="AskDroid icon: a dark notch HUD with one amber Ask button">
  &nbsp;AskDroid
</h1>

Press one hotkey on your Mac. A HUD drops from the camera notch. Ask **Pi** or **Droid**, paste images, watch the answer stream, and keep a Markdown file.

AskDroid is a small native macOS app that sits on top of your existing `pi` or `droid` command-line tool. It is not a chatbot of its own: it opens a direct JSON connection to the CLI you already have installed and shows the result in a notch-shaped HUD.

**On Windows?** Use [AskDroid for Windows](https://github.com/lsj5031/AskDroid-win).

> **Independent open-source client.** AskDroid is not made by or affiliated with [Pi](https://pi.dev) or [Factory](https://factory.ai).

![AskDroid promo: press the hotkey, watch the answer stream from the notch, hide it to a pill, resume past sessions](docs/media/askdroid-promo.gif)

## See it in action

[![AskDroid promo video poster: the HUD streaming an answer from the notch](docs/media/askdroid-promo-poster.png)](docs/media/askdroid-promo.mp4)

A 30-second silent tour of the real HUD: the composer, a streaming answer, the finished answer, the compact pill, session history and settings. [MP4](docs/media/askdroid-promo.mp4) · [WebM](docs/media/askdroid-promo.webm) · [Poster](docs/media/askdroid-promo-poster.png). The video is built from the app's own screenshot renders with `python tools/promo/build-promo.py`.

## What it does

- **One hotkey from any app.** The default is **⌃⌘D**. The HUD expands from the notch (or a floating capsule on non-notch Macs and external displays). There is no Dock icon and no menu bar item.
- **Ask Pi or Droid.** Pi is the default engine (`pi --mode rpc`). Switch to Droid (`droid exec --input-format stream-jsonrpc --output-format stream-jsonrpc`) in Settings.
- **Paste images.** Paste or drop PNG, JPEG, GIF or WebP images into a question. They are saved beside the answer.
- **Watch it work.** The answer streams token by token, with elapsed time and token counts. While a turn runs, **⌘Return** steers (Pi) or queues, and **⇧⌘Return** always queues. Click × on a queued message to drop it.
- **Keep the answer.** **⌘C** copies the whole answer when it is ready. Every answer is also saved as Markdown in `~/Library/Application Support/AskDroid/answers/`.
- **Hide it, keep the status.** Press **Esc** while a turn runs: the HUD collapses to a pill beside the notch. A finished pill shows the run time and fades after a few seconds; hover to keep it. A failure stays until you open the HUD.
- **Multi-turn and history.** The session stays alive between questions. Click the clock in the HUD header to list saved sessions (Pi: `~/.pi/agent/sessions`, Droid: `~/.factory/sessions`) for this workspace or every folder, and resume one in its own folder. Sessions started in the terminal show up there too.

<img src="docs/screenshots/composer.png" width="560" alt="AskDroid expanded from the notch with a question in the composer">

<img src="docs/screenshots/progress.png" width="560" alt="AskDroid streaming an answer from the notch, with Cancel, Copy, and a composer offering Queue and Steer">

<img src="docs/screenshots/answer.png" width="560" alt="AskDroid showing a finished answer with Copy, Open file, and New">

<img src="docs/screenshots/history.png" width="560" alt="AskDroid listing past Pi sessions with title, first prompt, age, message count, and folder">

<img src="docs/screenshots/pill.png" width="392" alt="AskDroid collapsed beside the notch, showing Thinking and elapsed time">

<img src="docs/screenshots/settings.png" width="560" alt="AskDroid settings hanging from the notch, with hotkey, model, reasoning, autonomy, directories, and launch at login">

## What you need

- macOS 14 or later on a Mac (Apple silicon or Intel; see [Known limits](#known-limits))
- A working [Pi CLI](https://pi.dev/docs/latest) (default) or [Droid CLI](https://docs.factory.ai/droid-exec/overview), signed in to your own model account
- Xcode / Swift 6 only if you build from source

## Install

**From a release (recommended):**

1. Download `AskDroid-0.2.0-macOS.zip` from the [latest release](https://github.com/lsj5031/AskDroid/releases/latest).
2. Unzip it and move `AskDroid.app` to `/Applications`.
3. Open the app once. The build is ad-hoc signed (not notarized), so macOS may block the first launch. Right-click **AskDroid** in Finder and choose **Open**, or run:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/AskDroid.app"
   ```

4. Press **⌃⌘D** from any app. The hotkey is the front door: the app runs as an accessory process with no Dock icon and no menu bar item.

Open the HUD, click the gear, and turn on **Launch at login** if you want it to start with your Mac. On a login-item launch the HUD stays hidden until you press the hotkey.

**Build from source:**

```bash
git clone https://github.com/lsj5031/AskDroid.git
cd AskDroid
./scripts/build-app.sh
open dist/AskDroid.app
```

The build needs Xcode command-line tools with Swift 6 on macOS 14+.

## Use it

1. Press **⌃⌘D** from any app.
2. Type a question. Paste or drop images. **⌘Return** asks, **Esc** hides.
3. While the agent works, watch the answer stream. Press **Esc** to collapse to the pill; click the pill or press the hotkey to open it again.
4. Copy the answer, open the saved Markdown file, or click **New** to start fresh.

Answers are saved as timestamped Markdown, with pasted images beside them:

```text
~/Library/Application Support/AskDroid/answers/
  pi-2026-08-20_22-30-00.md
  pi-2026-08-20_22-30-00-1.png
```

### Hotkey

Click the hotkey field in Settings and press a shortcut. It must include ⌘, ⌃, or ⌥. Chords that macOS or standard menus already use (⌘Q, ⌘Space, ⇧⌘4, …) are refused on the spot, and if another app owns the hotkey AskDroid says so under the field. **Reset** returns to ⌃⌘D.

### Settings

All settings are optional. A blank field means "use the CLI's defaults".

- **Engine:** Pi (default) or Droid
- **Hotkey:** default ⌃⌘D
- **Model override:** model name or provider pattern
- **Reasoning effort:** Default, Off, Minimal, Low, Medium, High, X-High, Max
- **Autonomy:** Droid only (Read-only, Low, Medium, High)
- **Working directory:** default `~/Library/Application Support/AskDroid/workspace`
- **Answers folder:** default `~/Library/Application Support/AskDroid/answers`
- **Pi / Droid binary:** auto-discovered on `PATH`, `~/.local/bin`, mise shims, npm global and Homebrew, or set a custom path
- **Launch at login**

## Permissions and privacy

- **No account, no telemetry, no tracking.** AskDroid has no analytics and no tracking domains. Its privacy manifest declares no collected data. It does not contact any server of its own.
- **Your CLI does the talking.** AskDroid sends prompts only to the `pi` or `droid` CLI on your Mac over stdio. Model requests go out through that CLI, using the provider and credentials you already set up there.
- **Local Network permission.** If your CLI talks to a model server on your local network (for example Ollama or a local MLX server), macOS asks for Local Network permission the first time. Click **Allow**. If the run fails with a connection error, enable AskDroid in **System Settings → Privacy & Security → Local Network**, quit and relaunch AskDroid, then ask again.
- **Droid autonomy.** With Droid, the default autonomy is **High**: Droid can edit files, run commands and push, scoped to the sandboxed working directory. Choose **Read-only** in Settings to turn tools off. Pi runs tools based on your prompt context.
- **Screen privacy.** The HUD window is excluded from normal screen capture (`NSWindow.sharingType = .none`) and the compact pill hides during system screenshots (⌘⇧3 / 4 / 5) and Screenshot.app. A hotkey-triggered panel still shows. ScreenCaptureKit recorders on macOS 15 and newer can still see the HUD.
- **Where data lives.** Settings, archived answers and the default workspace stay in `~/Library/Application Support/AskDroid/`. Session history is read from the Pi and Droid session folders.

## Known limits

- **macOS only.** There is no Linux build. Windows users can try [AskDroid for Windows](https://github.com/lsj5031/AskDroid-win).
- **Not notarized.** Release builds are ad-hoc signed, so Gatekeeper may ask you to open the app from Finder the first time.
- **Built for your Mac's architecture.** `install` and source builds produce a binary for the host architecture (Apple silicon or Intel), not a universal binary. Use the release zip that matches your Mac.
- **Dark only.** The HUD is charcoal with one amber accent. Light mode is not available.
- **Resumed sessions keep context, not a transcript.** When you resume a session, earlier messages stay in the agent's context; they are not replayed into the HUD. An empty transcript shows the earlier message count.
- **No interactive permission prompts.** The HUD does not show an agent's in-run permission prompts. Set Droid autonomy in Settings if you want tools limited.

## Feedback

Found a bug or have an idea? Open an issue on [GitHub Issues](https://github.com/lsj5031/AskDroid/issues). Please say which engine (Pi or Droid) and macOS version you use.

## Develop

```bash
swift build
swift test
./scripts/render-screenshots.sh   # refresh docs/screenshots from the HUD
python tools/promo/build-promo.py # rebuild docs/media promo video and GIF
```

See [CONTRIBUTING.md](CONTRIBUTING.md), [DESIGN.md](DESIGN.md) and [PRODUCT.md](PRODUCT.md).

## License

MIT — see [LICENSE](LICENSE).
