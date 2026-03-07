# comicinfo_generator

A Bash script that reads JSON metadata from comic archive comments (as written by [ComicTagger](https://github.com/comictagger/comictagger)), generates a [ComicInfo.xml](https://anansi-project.github.io/docs/comicinfo/intro) file validated against the v2.0 XSD schema, and repackages the archive.

Applications that read [ComicInfo.xml](https://anansi-project.github.io/docs/comicinfo/intro):

* [ComicRack](https://comicrack.cyolito.com/)
* [CDisplayEx](https://www.cdisplayex.com/)
* [YACReader](https://www.yacreader.com/)
* [ComicTagger](https://github.com/comictagger/comictagger)
* [Calibre (with ComicBook plugin or metadata import)](https://calibre-ebook.com/)
* [Komga](https://komga.org/)
* [Kavita](https://www.kavitareader.com/)
* [Ubooquity](https://vaemendis.net/ubooquity/)
* [Mylar3](https://github.com/mylar3/mylar3)
* [Perfect Viewer (Android)](https://play.google.com/store/apps/details?id=jp.ne.nekoeye.perfectviewer)
* [Tachiyomi](https://tachiyomi.org/)
* [ComicGlass](https://www.reimagineer.co.jp/)
* [SumatraPDF](https://www.sumatrapdfreader.org/free-pdf-reader.html)
* [Comic Seer](https://comicseer.org/)

## What it does

1. Reads the embedded comment from a CBZ or CBR archive.
2. Extracts JSON metadata from the comment (supports flat JSON and `ComicBookInfo/1.0`-wrapped formats).
3. Builds a `ComicInfo.xml` with proper type coercion (int, decimal, YesNo, Manga, AgeRating) and validates it against the [ComicInfo v2.0 XSD](https://github.com/anansi-project/comicinfo).
4. Extracts the archive contents and flattens any nested subdirectories.
5. Adds the generated `ComicInfo.xml` to the archive root.
6. Repackages everything into the target format (CBZ or CBR).
7. Preserves the original archive comment (ZIP-based formats only).

## Installation

Clone the repository:

```sh
git clone <repo-url>
cd comicinfo_generator
chmod +x comicinfo.sh
```

## Usage

```
./comicinfo.sh [options] <archive|directory> [outdir]
```

### Arguments

| Argument              | Description                                                    |
|-----------------------|----------------------------------------------------------------|
| `archive\|directory`  | A single `.cbz`/`.cbr` file, or a directory to scan recursively. |
| `outdir`              | Output directory (default: current directory).                 |

### Options

| Option              | Description                                                  |
|---------------------|--------------------------------------------------------------|
| `--output FORMAT`   | Output archive format: `cbz` (default), `cbr`, or `same`.   |
| `-h`, `--help`      | Show help message and exit.                                  |

### Examples

```sh
# Process a single archive (outputs .cbz by default)
./comicinfo.sh my_comic.cbz

# Process all archives in a directory
./comicinfo.sh ./comics/

# Keep the original archive format
./comicinfo.sh --output same ./comics/

# Convert everything to CBR
./comicinfo.sh --output cbr ./comics/ ./output/
```

## Dependencies

The script auto-detects available tools at startup. Most dependencies have fallbacks, so only a subset needs to be installed.

### Required

| Tool   | Purpose                        |
|--------|--------------------------------|
| `bash` | Shell (v4+ required).          |
| `jq`   | JSON parsing and XML generation. |

### Archive handling (at least one per format)

| Purpose             | Primary        | Fallbacks            |
|---------------------|----------------|----------------------|
| Extract ZIP/CBZ     | `7z`           | `unzip`              |
| Create ZIP/CBZ      | `zip`          | `7z`                 |
| Read ZIP comment    | `unzip`        | `python3`            |
| Write ZIP comment   | `python3`      | _(no fallback)_      |
| Extract RAR/CBR     | `rar`          | `unrar`, `7z`        |
| Create RAR/CBR      | `rar`          | _(no fallback)_      |
| Read RAR comment    | `unrar`        | `rar`                |

### Optional

| Tool        | Purpose                                         |
|-------------|--------------------------------------------------|
| `xmllint`   | XSD validation of generated `ComicInfo.xml`. Skipped if not available. |
| `curl`/`wget` | Fetches the XSD schema from GitHub. Falls back to the local `comicinfo_v2.0.xsd` bundled in the repo. |
| `file`      | MIME-type detection for archives with non-standard extensions. |

### Install on Debian/Ubuntu

```sh
sudo apt install jq unzip zip python3 libxml2-utils p7zip-full
```

### Install on macOS (Homebrew)

```sh
brew install jq p7zip python3
```

### Install on Arch Linux

```sh
sudo pacman -S jq unzip zip python p7zip libxml2
```
