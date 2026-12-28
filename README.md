# WebSnapshot
<!--!["WebSnapshot"](./WebSnapshot_v2.2.0_macOS_screenshot.png)-->

WebSnapshot is a macOS app for saving web pages as PDFs and organizing them in a searchable library. Use it to keep copies of articles, technical documentation, and product manuals you want to revisit. If you save the same page again, you can open earlier copies from its version history.

<img src="WebSnapshot_v2.2.0_macOS_screenshot.png" width="50%" alt="WebSnapshot v2.2.0">

## Save web pages

### Save a web page as a PDF

1. Open WebSnapshot and enter the page's address in the URL field.
2. Press Return or click **Load** to preview the page.
3. Click **Save PDF**.
4. Once the PDF is saved, click **Show in Library** to find it in your library.

In Settings, you can choose a default folder or pick a destination each time you save.

### Save from Safari

Use the Safari extension to send the current page's URL to WebSnapshot. WebSnapshot reloads the page before saving it as a PDF. Your Safari sign-in session, form entries, and other interactions with the page don't carry over.

## Organize and search your library

Add tags to group PDFs by topic or project, and mark frequently used documents as favorites. You can preview PDFs in the library or export them as files.

### Search by title, tag, or text

Search across PDF titles, tags, and document text. Optical character recognition (OCR) can also make text in images searchable. To narrow your results, switch to title-only or tag-only search.

### Revisit earlier versions

When you save the same page more than once, open **Version History** to browse copies by the date and time they were saved. You can refer back to an earlier edition of a manual or check what a product page said before it was updated.

## Sync with iCloud Drive

Turn on **Sync** in Settings to keep your PDFs and tags in sync across your Macs. The first time you enable sync, WebSnapshot asks for access to iCloud Drive and creates a `websnapshot` folder there.

## Protect saved PDFs with encryption

You can encrypt PDFs in your library and unlock them with your encryption password. On Macs that support Touch ID, you can also set up fingerprint unlocking.


## WSPDF File Format
[WSPDF File Format v1](WSPDF_File_Format_v1.md)

## Cryptography library
Based on Apple/Swift standard libraries.

**WebSnapshotCrypto**
- URL: [github.com/flucium/websnapshot-crypto](https://github.com/flucium/websnapshot-crypto)
- Version: [WebSnapshotCrypto v0.0.2](https://github.com/flucium/websnapshot-crypto/releases/tag/v0.0.2)

## Development
- Platform
    - macOS 27.3
- Xcode 
    - Version 27.3
- Visual Studio Code
    - Version: 1.151.1
- Icon Composer
    - Version: 27.3
- SF Symbols(Beta)
    - Version: 8.0
- LLM
    - ChatGPT
        - GPT-6.1 Sol
        - GPT-6.2 Sol
        - GPT-6.2 Astra
        - GPT-6.3 Astra
- Docker Desktop
    - Version: 4.103.0
    - Image(Container): ubuntu:24.04
- Programming languages
    - Swift
        - WebSnapshot: 5.0
        - WebSnapshotCrypto: swift-tools-version 6.4
    - Rust
        - Toolchain: stable-aarch64-apple-darwin
        - Version: 1.101.0

### Build command(sh)
- zsh build.sh
- zsh build.sh debug
- zsh build.sh release
- zsh build.sh clean
- zsh build.sh debug-clean
- zsh build.sh release-clean  
- zsh full-build.sh ./websnapshot ../websnapshot-crypto
- zsh full-build.sh ./websnapshot ../websnapshot-crypto debug
- zsh full-build.sh ./websnapshot ../websnapshot-crypto release
- zsh full-build.sh ./websnapshot ../websnapshot-crypto clean
- zsh full-build.sh ./websnapshot ../websnapshot-crypto debug-clean
- zsh full-build.sh ./websnapshot ../websnapshot-crypto release-clean
- zsh full-build.sh . ../websnapshot-crypto release && zsh package-release.sh

### Checksum
- e.g. zsh full-build.sh . ../websnapshot-crypto release && zsh package-release.sh
- zsh checksum.sh


## ToDo
[WebSnapshot](TODO_websnapshot.md)

[WebSnapshotCrypto](TODO_websnapshotcrypto.md)

[WSPDF File Format](TODO_wspdf_file_format.md)
