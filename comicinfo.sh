#!/usr/bin/env bash
set -euo pipefail

xsd_path="./comicinfo_v2.0.xsd"
inpath="${1:?usage: $0 <archive|directory> [outdir]}"
outdir="${2:-.}"
cwd=$(pwd)

if [ ! -f "$xsd_path" ]; then
  printf '%s\n' "Local XSD not found at $xsd_path" >&2
  exit 1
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

# Print messages to std err.
# @param string $1 Message.
# @returns void
err() {
	printf '%s\n' "$*" >&2
}

# Convert a string to lower case.
# @param string $1 String to process.
# @returns string lowercase string
lower() { 
	printf '%s' "$1" | awk '{print tolower($0)}'
}

# Extract the extension filetype from a filepath.
# @param string _archive filepath.
# @returns string the file extension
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

# Build ComicInfo XML with proper type coercion from $_json
# @param string _json JSON string to process.
# @returns string XML.
build_comicinfo() {
	local _json="${1:-}"
  local _xml
  _xml=$(printf '%s' "$_json" | jq -r '
		def esc: gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
		def el($tag; $val; $type):
		if $val == null or ($val | type) == "array" and ($val | length) == 0 then ""
		elif $type == "int" then
			if ($val | type) == "number" then "<" + $tag + ">" + ($val | floor | tostring) + "</" + $tag + ">"
			elif ($val | type) == "string" and ($val | test("^-?[0-9]+$")) then "<" + $tag + ">" + ($val | tonumber | floor | tostring) + "</" + $tag + ">"
			else ""
			end
		elif $type == "decimal" then
			if ($val | type) == "number" then "<" + $tag + ">" + ($val | tostring) + "</" + $tag + ">"
			elif ($val | type) == "string" and ($val | test("^-?[0-9]+(\\.[0-9]+)?$")) then "<" + $tag + ">" + ($val | tonumber | tostring) + "</" + $tag + ">"
			else ""
			end
		elif $type == "YesNo" then
			if ($val | type) == "boolean" then "<" + $tag + ">" + (if $val then "Yes" else "No" end) + "</" + $tag + ">"
			elif ($val | type) == "string" and ($val | test("^(Yes|No|Unknown)$"; "i")) then "<" + $tag + ">" + ($val | ascii_upcase) + "</" + $tag + ">"
			else ""
			end
		elif $type == "AgeRating" then
			if ($val | type) == "string" then "<" + $tag + ">" + ($val | esc) + "</" + $tag + ">" else "" end
		else
			"<" + $tag + ">" + ($val | tostring | esc) + "</" + $tag + ">"
		end;

		(try .["ComicBookInfo/1.0"] catch .) as $d |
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
		el("Day"; $d.publicationDay; "int"),
		el("Writer"; ($d.credits // [] | map(select(.role | test("writer"; "i")) | .person) | first) // $d.writer; "string"),
		el("Penciller"; ($d.credits // [] | map(select(.role | test("artist|pencill?er"; "i")) | .person) | first) // $d.penciller; "string"),
		el("Inker"; ($d.credits // [] | map(select(.role | test("inker"; "i")) | .person) | first) // $d.inker; "string"),
		el("Colorist"; ($d.credits // [] | map(select(.role | test("color"; "i")) | .person) | first) // $d.colorist; "string"),
		el("Letterer"; ($d.credits // [] | map(select(.role | test("letter"; "i")) | .person) | first) // $d.letterer; "string"),
		el("CoverArtist"; ($d.credits // [] | map(select(.role | test("cover"; "i")) | .person) | first) // $d.coverArtist; "string"),
		el("Editor"; ($d.credits // [] | map(select(.role | test("editor"; "i")) | .person) | first) // $d.editor; "string"),
		el("Publisher"; $d.publisher; "string"),
		el("Imprint"; $d.imprint; "string"),
		el("Genre"; (($d.tags // $d.genres // []) | map(select(type == "string")) | join(", ") | if length > 0 then . else null end); "string"),
		el("Web"; if $d.website then $d.website elif $d.web then $d.web else null end; "string"),
		el("PageCount"; if $d.pageCount then $d.pageCount elif $d.pages then $d.pages else null end; "int"),
		el("LanguageISO"; if $d.languageISO then $d.languageISO elif $d.language then $d.language else null end; "string"),
		el("Format"; $d.format; "string"),
		el("BlackAndWhite"; $d.blackAndWhite; "YesNo"),
		el("Manga"; $d.manga; "YesNo"),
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
  err "_json: $_json"
  err "_xml: $_xml"
	echo "$_xml"
}



# Extract comment from an archive (prints comment to stdout only)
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
      elif [[ -n "$use_bsdtar" ]]; then
        _out=$(bsdtar --list-comment -f "$_archive" 2>/dev/null) || _out=${_out:-}
        printf '%s\n' "$_out" | awk 'BEGIN{p=1} NF==0 {exit} {print}'
      else
        err 'Error: unzip or bsdtar is required to read zip comments'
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
      elif [[ -n "$use_bsdtar" ]]; then
        _out=$(bsdtar --list-comment -f "$_archive" 2>/dev/null) || _out=${_out:-}
        printf '%s\n' "$_out" | awk 'BEGIN{p=1} NF==0 {exit} {print}'
      else
        err 'Error: unrar, rar, or bsdtar is required to read rar comments'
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

# Add a comment to an existing archive.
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

# Covert JON from an archive comment
comicinfo_json() {
	local _comment="${1:-}"
  local _json

  # Normalize and extract JSON from comment
  _comment="$(printf '%s\n' "$_comment" | tr -d '\r')"
  _comment="$(printf '%s\n' "$_comment" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}')"

  # Try to extract first JSON object/array
  if [ -n "$use_grep" ]; then
    _json="$(printf '%s\n' "$_comment" | grep -oP '(?s)\{.*\}|\[.*\]' | head -n1 || true)"
  else
    # fallback to awk extraction if grep -P unavailable
    _json="$(printf '%s\n' "$_comment" | awk 'BEGIN{RS="";} { if (match($0,/\{[^]*\}|\[[^]*\]/,m)) print m[0]; }' | head -n1 || true)"
  fi

  if [ -z "$_json" ]; then
    # fallback: maybe the entire comment is JSON
    _json="$_comment"
  fi

	echo "$_json"
}

 # Extract an archive to a directory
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

# Compress a directory into a zip file
create_archive() {
	local _source_dir="$1"
	local _archive="$2"

  (cd "$_source_dir" && \
    if [ -n "$use_zip" ]; then
      zip -X -r -q "$_archive" . >/dev/null 2>&1
    elif [ -n "$use_7z" ]; then
      7z a -tzip -mx=9 -y "$_archive" . >/dev/null 2>&1
    else
      err "No zip tool available"
      return 1
    fi)

  if [ ! -f "$_archive" ]; then
    err "Archive creation failed for: $_source_dir"
    return 1
  fi
}

# Flatten a directory (move all file to the root of directory and delete any subdirectories).
flatten_dir() {
  local dir="$1"
  find "$dir" -mindepth 2 -type f -exec mv -t "$dir" -i '{}' +
  find "$dir" -type d -empty -delete
}

# Process a single archive.
#   extract the JSON comment from ComicTagger
#   generate ComicInfo.xml from the JSON
#   flatten any subdirectories in the archive
#   add ComicInfo.xml to the archive
#   convert the archive to cbz 
process_archive() {
  local _archive=$(realpath "$1")
  err "Processing: $_archive"
	local _ext=$(get_filepath_extension "$_archive")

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

  # Create output CBZ in source archive's directory (build in tmp then move)
  local _src_dir="$(dirname -- "$_archive")"
  local _base="${_archive##*/}"
  local _base_no_ext="${_base%.*}"
  local _out_cbz="$_src_dir/${_base_no_ext}.cbz"
  local _tmp_out="$_comicinfo_dir/out.zip"

	create_archive "$_workdir" "$_tmp_out"

  if [ ! -f "$_tmp_out" ]; then
    err "Archive creation failed for: $_tmp_out"
    return 3
  fi

	set_archive_comment "$_tmp_out" "$(printf '%s' "$_original_comment")"

  mv -f -- "$_tmp_out" "$_out_cbz"

	if [ -f "$_out_cbz" ]; then
		printf '%s\n' "Wrote: $_out_cbz"
		# Only delete original if it was CBR; if original was CBZ, replace it (remove original after creating new CBZ)
		case "$_ext" in
			cbr)
				rm -f -- "$_archive"
				;;
		esac
	else
		err "Failed to create output archive: $_out_cbz"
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
  process_archive "$a"
	exit_code=$?    
	if [ ! $exit_code -eq 0 ]; then
		err "process_archive function failed processing $a, exiting."
		exit 0
	fi
done

exit 0
