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
      <img src="screenshots/02-stats.png" alt="Expanded reading stats strip showing Today, Month, Reading, and Streak above the book shelf" width="320" /><br />
      <sub><strong>Stats Strip</strong> — tap the stats icon to expand</sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/03-calendar.png" alt="Centered monthly reading calendar heatmap with selected day breakdown" width="320" /><br />
      <sub><strong>Reading Calendar</strong> — tap the stats strip for daily logs</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="screenshots/04-settings.png" alt="Centered Settings modal with Progress Bar, Top Bar, Sort Books, Root Folders, Show Author, Genre Tags, and Open File Browser" width="320" /><br />
      <sub><strong>Settings</strong> — customize cover progress, top bar, sort order, and folders</sub>
    </td>
    <td align="center" width="50%">
      <img src="screenshots/05-book-menu.png" alt="Long-press book modal with cover thumbnail, Set Genre Tags, Edit Description, and Delete File actions" width="320" /><br />
      <sub><strong>Book Menu</strong> — long-press any book to edit or delete</sub>
    </td>
  </tr>
</table>

*Captured on an Onyx Boox Poke 4 Lite (6" E-Ink, 758×1024).*

---

## Features

- **Full-page reading layout.** Keeps your active book at the top with its cover, description, genres, and reading progress. Swipe up to scroll the hero away and browse your library full-screen.
- **Automatic opening excerpts.** When an EPUB, text PDF, FB2, HTML, or plain-text book has no description, Simple Home extracts the opening paragraph of Chapter 1—skipping covers, copyright pages, tables of contents, and prefaces—and caches it locally. Books without extractable text tighten into a compact layout with no blank gap.
- **Clean titles and genres.** Strips edition labels and subtitles on shelf cards, removes noise tags like `Read` or `General`, and trims `SUMMARY:` prefixes from descriptions.
- **On-demand stats and calendar.** Expand the stats strip for `Today`, `Month`, `Reading`, and `Streak` (`Finished` appears automatically once you complete a book). Tap the strip to browse your monthly reading heatmap and per-day book log from KOReader's statistics database.
- **Low memory at any library size.** Decodes covers only for the current page, then frees all image buffers the moment you open a book (~0.6–0.9 MB resident while reading, zero background timers).
- **E-Ink and Android phone ready.** Detects folders containing real books (ignoring loose PNG and JPG images), hides the Wi-Fi icon when Wi-Fi is off, and adapts margins, type scale, and landscape columns to phone screens.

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

### Navigation

- **Return from a book:** Press **Back** inside any book to return to Simple Home.
- **Open KOReader's File Browser:** Open **Settings → Open File Browser**, or long-press the Settings icon or clock.
- **Edit or delete a book:** Long-press any cover to edit genres, edit its description, or delete the file with inline confirmation.

---

## License & Credits

- **Plugin:** [MIT License](LICENSE) © 2026 zlobonski
- **Typeface:** [Inter](https://rsms.me/inter/) by Rasmus Andersson ([SIL OFL 1.1](simplehome.koplugin/fonts/OFL.txt))
- **Icons:** [Phosphor Icons](https://phosphoricons.com/) Regular ([MIT](https://github.com/phosphor-icons/core/blob/main/LICENSE))
