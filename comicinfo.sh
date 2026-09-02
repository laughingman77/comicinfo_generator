#!/usr/bin/env bash
set -euo pipefail

# Global configuration
xsd_url="https://raw.githubusercontent.com/anansi-project/comicinfo/main/schema/v2.0/ComicInfo.xsd"
xsd_local="./comicinfo_v2.0.xsd"
xsd_path=""
output_format="cbz"  # cbz, cbr, or same

# Parse CLI arguments
inpath=""
outdir="."

usage() {
  cat <<EOF
Usage: $0 [options] <archive|directory> [outdir]

Generate ComicInfo.xml from archive comment metadata and repackage
comic book archives (CBZ/CBR).

Arguments:
  archive|directory   A single archive file or a directory to scan
                      for .cbz/.cbr files.
  outdir              Output directory (default: current directory).

Options:
  --output FORMAT     Output archive format (default: cbz).
                        cbz   - ZIP-based comic archive
                        cbr   - RAR-based comic archive
                        same  - keep the same format as the input
  -h, --help          Show this help message and exit.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --output)
      output_format="${2:?--output requires a value (cbz, cbr, same)}"
      shift 2
      ;;
    *)
      if [ -z "$inpath" ]; then
        inpath="$1"
      else
        outdir="$1"
      fi
      shift
      ;;
  esac
done

if [ -z "$inpath" ]; then
  usage >&2
  exit 1
fi

# Validate global configuration
output_format="$(printf '%s' "$output_format" | awk '{print tolower($0)}')"
if ! printf '%s' "$output_format" | grep -qE '^(cbz|cbr|same)$'; then
  printf '%s\n' "Invalid --output value: $output_format (must be cbz, cbr, or same)" >&2
  exit 1
fi

cwd=$(pwd)

# Resolve XSD: fetch from upstream, fall back to local copy
use_curl="$(command -v curl || true)"
use_wget="$(command -v wget || true)"
xsd_tmp="$(mktemp 2>/dev/null || true)"

if [ -n "$xsd_tmp" ]; then
  if [ -n "$use_curl" ] && curl -fsSL --max-time 10 "$xsd_url" -o "$xsd_tmp" 2>/dev/null; then
    xsd_path="$xsd_tmp"
  elif [ -n "$use_wget" ] && wget -q --timeout=10 -O "$xsd_tmp" "$xsd_url" 2>/dev/null; then
    xsd_path="$xsd_tmp"
  else
    rm -f "$xsd_tmp"
  fi
fi

if [ -z "$xsd_path" ]; then
  if [ -f "$xsd_local" ]; then
    xsd_path="$xsd_local"
  else
    printf '%s\n' "Unable to fetch XSD from $xsd_url and local XSD not found at $xsd_local" >&2
    exit 1
  fi
fi

# Clean up fetched XSD on exit
if [ "$xsd_path" = "$xsd_tmp" ]; then
  trap 'rm -f "$xsd_tmp"' EXIT
fi

# Tools
use_unrar="$(command -v unrar || true)"
use_rar="$(command -v rar || true)"
use_7z="$(command -v 7z || true)"
use_zip="$(command -v zip || true)"
use_unzip="$(command -v unzip || true)"
use_zipinfo="$(command -v zipinfo || true)"
use_file="$(command -v file || true)"
use_xmllint="$(command -v xmllint || true)"
use_python3="$(command -v python3 || true)"
use_grep="$(command -v grep || true)"
use_bsdtar="$(command -v bsdtar || true)"

# Print one or more messages to stderr.
# @param string $@ Messages to print.
# @returns void
err() {
	printf '%s\n' "$*" >&2
}

# Convert a string to lowercase.
# @param string $1 String to convert.
# @returns string Lowercase string.
lower() {
	printf '%s' "$1" | awk '{print tolower($0)}'
}

# Extract the archive type extension from a filepath.
# Falls back to MIME-type detection if the extension is unrecognised.
# @param string $1 Archive filepath.
# @returns string Lowercase extension (cbr, cbz, rar, or zip).
get_filepath_extension() {
	local _archive="${1:-}"
  local _ext="${_archive##*.}"
  _ext="$(lower "$_ext")"
  if ! printf '%s' "$_ext" | grep -E -qi '^(cbr|cbz|rar|zip)$'; then
    if [ -n "$use_file" ]; then
      mime="$(file -b --mime-type -- "$_archive" 2>/dev/null || true)"
      case "$mime" in
        application/x-rar*|application/vnd.rar)
					_ext=rar
					;;
        application/zip)
					_ext=zip
					;;
        *)
					err "Unsupported archive type: $_archive"; return 1
					;;
      esac
    else
      err "Unsupported archive type: $_archive"; return 1
    fi
  fi
	echo "$_ext"
}

# Build a ComicInfo.xml string from a JSON metadata object.
# Coerces values to the correct XSD types (int, decimal, YesNo, Manga, AgeRating).
# Supports both flat JSON and ComicBookInfo/1.0-wrapped JSON.
# @param string $1 JSON string containing comic metadata.
# @returns string ComicInfo XML document.
build_comicinfo() {
	local _json="${1:-}"
  local _xml
  _xml=$(printf '%s' "$_json" | jq -r '
		def esc: gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
		def arr2str: if type == "array" then map(tostring) | join(", ") else tostring end;
		def el($tag; $val; $kind):
		if $val == null or ($val | type) == "array" and ($val | length) == 0 or ($val | type) == "string" and ($val | length) == 0 then ""
		elif $kind == "int" then
			if ($val | type) == "number" then "<" + $tag + ">" + ($val | floor | tostring) + "</" + $tag + ">"
			elif ($val | type) == "string" and ($val | test("^-?[0-9]+$")) then "<" + $tag + ">" + ($val | tonumber | floor | tostring) + "</" + $tag + ">"
			else ""
			end
		elif $kind == "decimal" then
			if ($val | type) == "number" then "<" + $tag + ">" + ($val | tostring) + "</" + $tag + ">"
			elif ($val | type) == "string" and ($val | test("^-?[0-9]+(\\.[0-9]+)?$")) then "<" + $tag + ">" + ($val | tonumber | tostring) + "</" + $tag + ">"
			else ""
			end
		elif $kind == "YesNo" then
			if ($val | type) == "boolean" then "<" + $tag + ">" + (if $val then "Yes" else "No" end) + "</" + $tag + ">"
			elif ($val | type) == "string" then
				if ($val | test("^yes$"; "i")) then "<" + $tag + ">Yes</" + $tag + ">"
				elif ($val | test("^no$"; "i")) then "<" + $tag + ">No</" + $tag + ">"
				elif ($val | test("^unknown$"; "i")) then "<" + $tag + ">Unknown</" + $tag + ">"
				else ""
				end
			else ""
			end
		elif $kind == "Manga" then
			if ($val | type) == "boolean" then "<" + $tag + ">" + (if $val then "Yes" else "No" end) + "</" + $tag + ">"
			elif ($val | type) == "string" then
				if ($val | test("^yesandrighttoleft$"; "i")) then "<" + $tag + ">YesAndRightToLeft</" + $tag + ">"
				elif ($val | test("^yes$"; "i")) then "<" + $tag + ">Yes</" + $tag + ">"
				elif ($val | test("^no$"; "i")) then "<" + $tag + ">No</" + $tag + ">"
				elif ($val | test("^unknown$"; "i")) then "<" + $tag + ">Unknown</" + $tag + ">"
				else ""
				end
			else ""
			end
		elif $kind == "AgeRating" then
			if ($val | type) == "string" then "<" + $tag + ">" + ($val | esc) + "</" + $tag + ">" else "" end
		else
			"<" + $tag + ">" + ($val | arr2str | esc) + "</" + $tag + ">"
		end;

		(.["ComicBookInfo/1.0"] // .) as $d |
		[
		el("Title"; if $d.title then $d.title elif $d.series then $d.series else null end; "string"),
		el("Series"; if $d.series then $d.series elif $d.title then $d.title else null end; "string"),
		el("Number"; if $d.issue then $d.issue elif $d.number then $d.number else null end; "string"),
		el("Count"; $d.count; "int"),
		el("Volume"; $d.volume; "int"),
		el("AlternateSeries"; $d.alternateSeries; "string"),
		el("AlternateNumber"; $d.alternateNumber; "string"),
		el("AlternateCount"; $d.alternateCount; "int"),
		el("Summary"; if $d.comments then $d.comments elif $d.summary then $d.summary elif $d.description then $d.description else null end; "string"),
		el("Notes"; $d.notes; "string"),
		el("Year"; if $d.publicationYear then $d.publicationYear elif $d.year then $d.year else null end; "int"),
		el("Month"; if $d.publicationMonth then $d.publicationMonth elif $d.month then $d.month else null end; "int"),
		el("Day"; if $d.publicationDay then $d.publicationDay elif $d.day then $d.day else null end; "int"),
		el("Writer"; ($d.credits // [] | map(select(.role | test("writer"; "i")) | .person) | if length > 0 then join(", ") else null end) // ($d.writer | if type == "array" then if length > 0 then join(", ") else null end else . end); "string"),
		el("Penciller"; ($d.credits // [] | map(select(.role | test("artist|pencill?er"; "i")) | .person) | if length > 0 then join(", ") else null end) // ($d.penciller | if type == "array" then if length > 0 then join(", ") else null end else . end); "string"),
		el("Inker"; ($d.credits // [] | map(select(.role | test("inker"; "i")) | .person) | if length > 0 then join(", ") else null end) // ($d.inker | if type == "array" then if length > 0 then join(", ") else null end else . end); "string"),
		el("Colorist"; ($d.credits // [] | map(select(.role | test("color"; "i")) | .person) | if length > 0 then join(", ") else null end) // ($d.colorist | if type == "array" then if length > 0 then join(", ") else null end else . end); "string"),
		el("Letterer"; ($d.credits // [] | map(select(.role | test("letter"; "i")) | .person) | if length > 0 then join(", ") else null end) // ($d.letterer | if type == "array" then if length > 0 then join(", ") else null end else . end); "string"),
		el("CoverArtist"; ($d.credits // [] | map(select(.role | test("cover"; "i")) | .person) | if length > 0 then join(", ") else null end) // ($d.coverArtist | if type == "array" then if length > 0 then join(", ") else null end else . end); "string"),
		el("Editor"; ($d.credits // [] | map(select(.role | test("editor"; "i")) | .person) | if length > 0 then join(", ") else null end) // ($d.editor | if type == "array" then if length > 0 then join(", ") else null end else . end); "string"),
		el("Publisher"; $d.publisher; "string"),
		el("Imprint"; $d.imprint; "string"),
		el("Genre"; (($d.tags // $d.genres // $d.genre // []) | map(select(type == "string")) | join(", ") | if length > 0 then . else null end); "string"),
		el("Web"; if $d.website then $d.website elif $d.web then $d.web else null end; "string"),
		el("PageCount"; if $d.pageCount then $d.pageCount elif $d.pages then $d.pages else null end; "int"),
		el("LanguageISO"; if $d.languageISO then $d.languageISO elif $d.language then $d.language else null end; "string"),
		el("Format"; $d.format; "string"),
		el("BlackAndWhite"; $d.blackAndWhite; "YesNo"),
		el("Manga"; $d.manga; "Manga"),
		el("Characters"; if ($d.characters != null and ($d.characters | length) > 0) then ($d.characters | map(tostring) | join(", ")) else null end; "string"),
		el("Teams"; $d.teams; "string"),
		el("Locations"; $d.locations; "string"),
		el("ScanInformation"; $d.scanInformation; "string"),
		el("StoryArc"; if $d.storyArc then $d.storyArc elif $d.storyarc then $d.storyarc else null end; "string"),
		el("SeriesGroup"; $d.seriesGroup; "string"),
		el("AgeRating"; $d.ageRating; "AgeRating"),
		el("CommunityRating"; $d.communityRating; "decimal"),
		el("MainCharacterOrTeam"; $d.mainCharacterOrTeam; "string"),
		el("Review"; $d.review; "string")
		] | map(select(length > 0)) | join("\n")
  ')

  _xml="<?xml version=\"1.0\" encoding=\"utf-8\"?>
<ComicInfo xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">
$_xml
</ComicInfo>"
	echo "$_xml"
}
 
# Extract the embedded comment from a ZIP/RAR archive.
# Supports CBZ/ZIP (via unzip or python3) and CBR/RAR (via unrar or rar).
# @param string $1 Archive filepath.
# @returns string Archive comment text (stdout).
get_archive_comment() {
  local _archive="$1"
	err "_archive: $_archive"
  if [[ -z "$_archive" ]]; then
    err 'Usage: get_archive_comment <archive-file>'
    return 1
  fi
  if [[ ! -f "$_archive" ]]; then
    err "Error: file not found: $_archive"
    return 2
  fi

  local _ext=$(get_filepath_extension "$_archive")
  _ext=${_ext,,}  # lowercase
  local _out
  case "$_ext" in
    cbz|zip)
      if [[ -n "$use_unzip" ]]; then
        _out=$(unzip -zqq "$_archive" 2>/dev/null) || _out=${_out:-}
        # print up to first blank line followed by "Archive" (if present), else all non-blank lines
        printf '%s\n' "$_out" | awk 'BEGIN{p=1} NF==0 {exit} {print}'
      elif [[ -n "$use_python3" ]]; then
        _out=$(python3 -c "
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], 'r') as z:
    c = z.comment
    if c: sys.stdout.buffer.write(c)
" "$_archive" 2>/dev/null) || _out=${_out:-}
        printf '%s\n' "$_out"
      else
        err 'Error: unzip or python3 is required to read zip comments'
        return 5
      fi
      ;;
    cbr|rar)
      if [[ -n "$use_unrar" ]]; then
        _out=$(unrar l -p- "$_archive" 2>/dev/null) || _out=${_out:-}
        # print lines after "Archive comment" up to the first blank line or the "Archive:" header
        printf '%s\n' "$_out" | awk 'BEGIN{p=0} /^Archive comment[:]*$/ { p=1; next } /^Archive[: ]/ { exit } p{if(length($0)) print}'
      elif [[ -n "$use_rar" ]]; then
        _out=$(rar l -p- "$_archive" 2>/dev/null) || _out=${_out:-}
        printf '%s\n' "$_out" | awk 'BEGIN{p=0} /^Archive comment[:]*$/ { p=1; next } /^Archive[: ]/ { exit } p{if(length($0)) print}'
      else
        err 'Error: unrar or rar is required to read rar comments'
        return 5
      fi
      ;;
    *)
      err "Error: unsupported archive extension: $_ext"
      return 6
      ;;
  esac

  return 0
}

# Set the ZIP comment on an existing archive using Python's zipfile module.
# @param string $1 Archive filepath (must be a ZIP/CBZ).
# @param string $2 Comment string (or pass via stdin if omitted).
# @returns void
set_archive_comment() {
  local _archive="$1"
  local _json="${2:-}"   # accept second arg or read from stdin if empty
  local _tmp _proc

  if [[ -z "$_archive" ]]; then
    err 'Usage: set_archive_comment <archive.zip> <json-string> (or pipe JSON to stdin)'
    return 2
  fi

  if [[ -z "$_json" ]]; then
    _json="$(cat -)"    # read stdin if no second arg
  fi

  if [[ -z "$_json" ]]; then
    err 'Error: no JSON provided (argument or stdin)'
    return 3
  fi

  _tmp="$(mktemp)" || { err 'Error: mktemp'; return 4; }
  printf '%s' "$_json" >"$_tmp" || { err 'Error: writing temp'; rm -f "$_tmp"; return 5; }

  # write comment
  local _proc="$(mktemp)" || exit 1
  awk 'BEGIN{ORS="";} {gsub(/\r/,""); gsub(/\n/,"\n"); printf "%s", $0}' "$_tmp" >"$_proc"
  python3 - <<'PY' "$_archive" "$_proc"
import sys, zipfile
arc, proc = sys.argv[1], sys.argv[2]
with open(proc,'rb') as f:
  data = f.read()
  with zipfile.ZipFile(arc,'a') as z:
    z.comment = data
PY
  rm -f "$_proc"

  rm -f "$_tmp"
}

# Extract a JSON object or array from an archive comment string.
# Strips carriage returns, trims trailing blank lines, and isolates the
# first JSON structure found. Falls back to using the raw comment if no
# JSON delimiters are detected.
# @param string $1 Raw archive comment text.
# @returns string Extracted JSON string.
comicinfo_json() {
	local _comment="${1:-}"
  local _json

  # Normalize and extract JSON from comment
  _comment="$(printf '%s\n' "$_comment" | tr -d '\r')"
  _comment="$(printf '%s\n' "$_comment" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

  # Try to extract first JSON object/array (handles multiline JSON)
  if [ -n "$use_python3" ]; then
    _json="$(printf '%s' "$_comment" | python3 -c "
import sys, re
text = sys.stdin.read()
m = re.search(r'\{[\s\S]*\}|\[[\s\S]*\]', text)
if m: print(m.group(), end='')
" || true)"
  elif [ -n "$use_grep" ]; then
    _json="$(printf '%s\n' "$_comment" | grep -zoP '\{[\s\S]*\}|\[[\s\S]*\]' | tr -d '\0' | head -n1 || true)"
  else
    # fallback to awk extraction if grep -P unavailable
    _json="$(printf '%s\n' "$_comment" | awk 'BEGIN{RS="\0"} { if (match($0,/\{[^}]*\}|\[[^\]]*\]/)) print substr($0,RSTART,RLENGTH); }' | head -n1 || true)"
  fi

  if [ -z "$_json" ]; then
    # fallback: maybe the entire comment is JSON
    _json="$_comment"
  fi

	echo "$_json"
}

# Extract an archive into a target directory.
# Supports CBR/RAR (via rar, unrar, or 7z) and CBZ/ZIP (via 7z or unzip).
# @param string $1 Archive filepath.
# @param string $2 Destination directory.
# @returns void
extract_archive() {
  local _archive="$1"
  local _dir="$2"
	local _ext=$(get_filepath_extension "$_archive")
  case "$_ext" in
    cbr|rar)
      if [ -n "$use_rar" ]; then
        (cd "$_dir" && rar x -- "$_archive" >/dev/null 2>&1)
      elif [ -n "$use_unrar" ]; then
        (cd "$_dir" && unrar x -inul -- "$_archive" >/dev/null 2>&1)
      elif [ -n "$use_7z" ]; then
        (cd "$_dir" && 7z x -y -- "$_archive" >/dev/null 2>&1)
      else
        err "No tool to extract RAR: $_archive"
        return 1
      fi
      ;;
    cbz|zip)
      if [ -n "$use_7z" ]; then
        (cd "$_dir" && 7z x -y -- "$_archive" >/dev/null 2>&1)
      elif [ -n "$use_unzip" ]; then
			err "zip 2"
        (cd "$_dir" && unzip -qq -- "$_archive")
      else
        err "No tool to extract ZIP: $_archive"
        return 1
      fi
      ;;
  esac
}

# Compress a directory into an archive.
# @param string $1 _source_dir Source directory to compress.
# @param string $2 _archive Output archive filepath.
# @param string $3 _ext Archive type: "zip" (default) or "rar".
# @returns void
create_archive() {
	local _source_dir="$1"
	local _archive="$2"
	local _ext="${3:-zip}"

  case "$_ext" in
    rar)
      (cd "$_source_dir" && \
        if [ -n "$use_rar" ]; then
          rar a -r -ep1 "$_archive" . >/dev/null 2>&1
        else
          err "No rar tool available (rar is required to create RAR archives)"
          return 1
        fi)
      ;;
    zip|*)
      (cd "$_source_dir" && \
        if [ -n "$use_zip" ]; then
          zip -X -r -q "$_archive" . >/dev/null 2>&1
        elif [ -n "$use_7z" ]; then
          7z a -tzip -mx=9 -y "$_archive" . >/dev/null 2>&1
        else
          err "No zip tool available"
          return 1
        fi)
      ;;
  esac

  if [ ! -f "$_archive" ]; then
    err "Archive creation failed for: $_source_dir"
    return 1
  fi
}

# Flatten a directory by moving all nested files to the root and removing empty subdirectories.
# @param string $1 Directory to flatten.
# @returns void
flatten_dir() {
  local dir="$1"
  find "$dir" -mindepth 2 -type f -exec mv -t "$dir" -i '{}' +
  find "$dir" -type d -empty -delete
}

# Process a single comic archive end-to-end:
#   1. Extract the JSON comment (ComicTagger metadata) from the archive.
#   2. Build and validate a ComicInfo.xml from the JSON.
#   3. Extract the archive contents and flatten any subdirectories.
#   4. Add ComicInfo.xml to the contents.
#   5. Repackage into the target format (cbz or cbr).
#   6. Preserve the original archive comment (zip-based formats only).
# @param string $1 Archive filepath.
# @param string $2 Output format: "cbz", "cbr", or "same".
# @returns void
process_archive() {
  local _archive=$(realpath "$1")
  local _out_format="${2:-cbz}"
  err "Processing: $_archive"
	local _ext=$(get_filepath_extension "$_archive")

  # Capture original ownership/permissions so the rewritten archive can
  # keep matching them (mktemp + mv would otherwise leave it owned by
  # the invoking user with the local umask's mode).
  local _orig_uid _orig_gid _orig_mode
  _orig_uid="$(stat -c '%u' "$_archive" 2>/dev/null || true)"
  _orig_gid="$(stat -c '%g' "$_archive" 2>/dev/null || true)"
  _orig_mode="$(stat -c '%a' "$_archive" 2>/dev/null || true)"

  # Resolve "same" to the input archive's format
  if [ "$_out_format" = "same" ]; then
    case "$_ext" in
      cbr|rar) _out_format="cbr" ;;
      *)       _out_format="cbz" ;;
    esac
  fi

  # Create temp directories
	local _comicinfo_dir="$(mktemp -d)"
	local _comicinfo="$_comicinfo_dir/ComicInfo.xml"
  local _workdir="$(mktemp -d)"
  trap 'rm -rf -- "$_comicinfo_dir" "$_workdir"' RETURN

  local _original_comment=$(get_archive_comment "$_archive" 2>/dev/null)
  if [ -z "$_original_comment" ]; then
    err "No archive comment for: $_archive"
		return 1
  else
		local _json=$(comicinfo_json "$_original_comment")
		local _xml=$(build_comicinfo "$_json")
		printf '%s\n' "$_xml" > "$_comicinfo"

		# Validate XML against XSD
		if [ -n "$use_xmllint" ]; then
			local _validate_err
			_validate_err="$_comicinfo_dir/validate.err"
			if ! xmllint --noout --schema "$xsd_path" "$_comicinfo" 2>"$_validate_err"; then
				err "XSD validation failed for: $_archive"
				sed 's/^/  /' "$_validate_err" >&2
				return 2
			fi
		fi
	fi

  extract_archive "$_archive" "$_workdir"
  flatten_dir "$_workdir"
	if [ -f "$_comicinfo" ]; then
	  cp -- "$_comicinfo" "$_workdir/"
	fi

  # Create output archive in source archive's directory (build in tmp then move)
  local _src_dir="$(dirname -- "$_archive")"
  local _base="${_archive##*/}"
  local _base_no_ext="${_base%.*}"
  local _out_file="$_src_dir/${_base_no_ext}.${_out_format}"

  local _arc_type="zip"
  local _tmp_ext="zip"
  if [ "$_out_format" = "cbr" ]; then
    _arc_type="rar"
    _tmp_ext="rar"
  fi
  local _tmp_out="$_comicinfo_dir/out.${_tmp_ext}"

	create_archive "$_workdir" "$_tmp_out" "$_arc_type"

  if [ ! -f "$_tmp_out" ]; then
    err "Archive creation failed for: $_tmp_out"
    return 3
  fi

  # Only set archive comment on zip-based formats
  if [ "$_arc_type" = "zip" ]; then
    set_archive_comment "$_tmp_out" "$(printf '%s' "$_original_comment")"
  fi

  mv -f -- "$_tmp_out" "$_out_file"

	if [ -f "$_out_file" ]; then
		printf '%s\n' "Wrote: $_out_file"

		# Restore original ownership/permissions on a best-effort basis.
		# A full chown only succeeds when run as root; otherwise fall
		# back to chgrp (works if we're a member of the original group)
		# so the file at least keeps the library's expected mode/group.
		if [ -n "$_orig_mode" ]; then
			if [ -n "$_orig_uid" ] && [ -n "$_orig_gid" ]; then
				chown -- "$_orig_uid:$_orig_gid" "$_out_file" 2>/dev/null \
					|| chgrp -- "$_orig_gid" "$_out_file" 2>/dev/null || true
			fi
			chmod -- "$_orig_mode" "$_out_file" 2>/dev/null || true
		fi

		# Delete original if the output has a different name
		if [ "$_archive" != "$_out_file" ] && [ -f "$_archive" ]; then
			rm -f -- "$_archive"
		fi
	else
		err "Failed to create output archive: $_out_file"
		return 4
	fi

  return 0
}

mkdir -p -- "$outdir"
outdir="$(cd "$outdir" && pwd)"

# Find files
files_to_process=()
if [ -d "$inpath" ]; then
  while IFS= read -r -d '' f; do
    files_to_process+=("$f")
  done < <(find "$inpath" -type f \( -iname '*.cbr' -o -iname '*.cbz' \) -print0)
elif [ -f "$inpath" ]; then
  files_to_process+=("$inpath")
else
  err "Not a file or directory: $inpath"
  exit 1
fi

if [ ${#files_to_process[@]} -eq 0 ]; then
  err "No archive files found to process."
  exit 0
fi

# Main loop
for a in "${files_to_process[@]}"; do
  process_archive "$a" "$output_format"
	exit_code=$?    
	if [ ! $exit_code -eq 0 ]; then
		err "process_archive function failed processing $a, exiting."
		exit 0
	fi
done

exit 0
