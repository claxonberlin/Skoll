# Skoll

An exploration into better web browser interfaces, built on WebKit for macOS.

> [!WARNING]
> **Skoll is not meant to be your daily browser.** It is an interface experiment, not a replacement for real projects such as Firefox, Safari or Brave.
>
> Skoll is fully AI-coded. I recommend never using any fully AI-coded browser: a browser handles your passwords, accounts and private data, and needs the security work of a dedicated team.

![A tab in the sidebar showing playback controls for its audio](docs/gifs/audio-row.gif)

## Ideas it explores

- **Rich Tabs:** tabs in the sidebar unfold rows for what's going on in them, such as media, calls, downloads, notifications and find in page
- **Containers** that keep sites' cookies and storage apart
- **Backgrounds** that run under the whole window, with Liquid Glass for the current tab

## Building

For trying it out or looking at the code. Needs macOS 27 and Swift 6.4.

```bash
./scripts/build.sh
```

The app ends up in `build/Skoll.app`.
