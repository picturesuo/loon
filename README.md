<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/lake-dark.jpg">
  <img src="docs/images/lake-light.jpg" width="100%" alt="A very small loon, with its shadow and wake, on a wide lake of thick, ridged blue paint">
</picture>

<h1 align="center">Loon</h1>

<p align="center"><strong>Bring your Arc sidebar home.</strong><br>Your spaces, folders and favorites, in a free, open-source browser for Mac.</p>

<p align="center"><a href="https://github.com/picturesuo/loon/releases/latest"><strong>Download for Mac</strong></a> · <a href="https://loonbrowser.com/#loon-demo">Try it in your browser</a> · <a href="https://loonbrowser.com/">loonbrowser.com</a></p>

<p align="center"><sub>Free, no account to browse, no tracking. Apple silicon, macOS 15.4 or later.</sub></p>

## How it works

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/how-it-works-dark.png">
  <img src="docs/images/how-it-works-light.png" width="600" alt="Loon's sidebar beside a sample page, numbered 1 to 5: the address field, six favorites, the Lake house folder, today's tabs and the row of spaces">
</picture></p>

1. **Address.** Type a site or a search, or press <kbd>⌘T</kbd> anywhere.
2. **Favorites.** Your main apps, one click away.
3. **Folders.** Name one and drag tabs in. They stay until you remove them.
4. **Today's tabs.** Leave one alone for 12 hours and it moves to the archive.
5. **Spaces.** Home and work, kept apart. Swipe to switch.

## Coming from Arc?

One click brings over your spaces, folders, favorites, tabs and archive. Changed your mind? Undo it within 30 seconds. [How the move works](docs/import.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/arc-dark.png">
  <img src="docs/images/arc-light.png" width="100%" alt="Loon just after moving a sample Arc setup: Arc is here, 3 spaces, 6 favorites, 14 tabs, 1 folder and 4 archived, with Undo">
</picture>

## How Loon's maker uses it

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/setup-dark.png">
  <img src="docs/images/setup-light.png" width="229" alt="The sidebar of Loon's maker: Google, Spotify, Slack, YouTube, X and ChatGPT as favorites, a Homework folder, two tabs and a row of four spaces">
</picture></p>

- **Four spaces**, switched from the row at the bottom.
- **Six favorites**, the same in every space.
- **One folder** for homework.

<sub>The maker's real sidebar, filmed with its pages closed. Three favorites are swapped for better-known sites, and one tab is left out.</sub>

## Get Loon

```sh
brew install --cask picturesuo/tap/loon
```

Or [download the disk image](https://github.com/picturesuo/loon/releases/latest). If macOS says it could not verify Loon, click **Done**, then **Open Anyway** in System Settings, Privacy & Security ([step by step](docs/install.md#open-a-build-macos-blocks)). After that, Loon updates itself.

[Everything Loon does](docs/features.md) · [Install and remove](docs/install.md) · [Privacy](docs/privacy.md) · [Build it](docs/macos.md) · [Ask for a feature](https://loonbrowser.com/requests.html) · [Help out](CONTRIBUTING.md)

## License

Code: [MPL 2.0](LICENSE). The Loon name and its app icons (`macOS/App/Icons`) are not covered by that license.

The ad and tracker blocker is made from EasyList and EasyPrivacy by the EasyList authors
(<https://easylist.to/>), used under the Creative Commons Attribution-ShareAlike 3.0 Unported license; the
copies in `macOS/App/FilterLists` and the list converted from them are under that license, not the Mozilla
Public License. See `macOS/App/FilterLists/NOTICE.txt`.

<sub>By Good Company Company; contributors are in [AUTHORS](AUTHORS). Loon is not affiliated with Arc or The Browser Company. App icons in the pictures belong to their owners: Proton ([proton.me](https://proton.me/)), Telegram, Figma, Trello, Google, Spotify, Slack, YouTube, X and OpenAI (ChatGPT). Loon is not affiliated with, sponsored by or endorsed by any of them.</sub>
