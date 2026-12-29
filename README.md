# Simple Home

A monochrome home screen plugin for [KOReader](https://github.com/koreader/koreader), designed for E-Ink readers and Android phones.

**[Download `simplehome.koplugin.zip` (v2.0.0)](https://github.com/zlobonski/simplehome.koplugin/releases/latest)**

---

<p align="center">
  <img src="screenshots/01-home.png" alt="Simple Home screen displaying The Myth of Sisyphus as the active hero card above a three-column library shelf" width="380" />
</p>

<table>
  <tr>
    <td align="center" width="50%">
      <img src="screenshots/02-stats.png" alt="Stats Strip" width="320" /><br />
      <sub><strong>Stats Strip</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/03-calendar.png" alt="Reading Calendar" width="320" /><br />
      <sub><strong>Reading Calendar</strong></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="screenshots/04-settings.png" alt="Settings" width="320" /><br />
      <sub><strong>Settings</strong></sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/05-book-menu.png" alt="Book Menu" width="320" /><br />
      <sub><strong>Book Menu</strong></sub>
    </td>
  </tr>
</table>

---

## Features

- **Focused reading layout.** Keeps your current book at the top with its cover, summary, genres, and reading progress. Swipe up to scroll the hero away and browse your library full-screen.
- **Automatic opening excerpts.** Pulls the opening paragraph of Chapter 1 when a book has no description—skipping covers, copyright pages, tables of contents, and prefaces—and caches it locally (EPUB, text PDF, FB2, HTML, TXT, and MD).
- **Quiet stats and calendar.** Expand the stats strip for `Today`, `Month`, `Reading`, and `Streak` (`Finished` appears automatically once you complete a book), or tap it to view your monthly reading heatmap and daily book log.
- **Clean library metadata.** Strips subtitle and edition clutter on shelf covers, removes noisy tags like `Read` or `General`, ignores loose PNG and JPG images, and auto-detects folders containing real books.
- **Lightweight and cross-device.** Decodes covers one page at a time for large libraries, frees all image buffers when you open a book (~0.6–0.9 MB resident while reading), and adapts cleanly across E-Ink readers and Android phones.

---

## Install

1. Download **`simplehome.koplugin.zip`** from the [Releases page](https://github.com/zlobonski/simplehome.koplugin/releases/latest). Use the release asset rather than GitHub's source ZIP, which nests the plugin inside an extra folder KOReader ignores.
2. Unzip and copy `simplehome.koplugin` into your KOReader `plugins/` directory:

   | Device | Plugins Directory |
   |---|---|
   | **Android / Onyx Boox** | `/storage/emulated/0/koreader/plugins/` |
   | **Kobo** | `.adds/koreader/plugins/` |
   | **Kindle** | `koreader/plugins/` |
   | **PocketBook** | `applications/koreader/plugins/` |

3. Restart KOReader. Bundled **Inter** fonts install into `koreader/fonts/simplehome/` automatically on first launch.
4. Set Simple Home as your start screen: open the File Browser top menu → **File browser (cabinet icon)** → **Start with** → **Simple Home**.

---

## License & Credits

- **Plugin:** [MIT License](LICENSE) © 2026 zlobonski
- **Typeface:** [Inter](https://rsms.me/inter/) by Rasmus Andersson ([SIL OFL 1.1](simplehome.koplugin/fonts/OFL.txt))
- **Icons:** [Phosphor Icons](https://phosphoricons.com/) Regular ([MIT](https://github.com/phosphor-icons/core/blob/main/LICENSE))
