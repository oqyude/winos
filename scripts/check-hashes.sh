#!/usr/bin/env bash
# scripts/check-hashes.sh — does every manifest's `hash` match what GitHub
# actually serves for that asset?
#
# WHY (2026-12-04, T5)
# --------------------
# `checkver` compares VERSIONS. A vendor that RE-UPLOADS a built asset under an
# existing tag keeps the version correct and makes every manifest hash stale:
# every install then fails on the hash check, and no scheduled update notices
# (README.md, "A re-uploaded asset under an unchanged tag is invisible to that
# CI"). incy-desktop is exactly this: 3.9.5 published, the windows zip replaced
# on 2026-12-03, hash in the bucket still the pre-upload one.
#
# The authoritative value is `assets[].digest` from the GitHub Releases API —
# sha256 computed by GitHub over the bytes it serves. This script compares it
# with the bucket.
#
# STATUS (one line per manifest, `<name>: <status>`):
#   ok             hash matches the digest
#   stale-hash     digest differs  -> EXIT 1 (the only failing status)
#   stale-version  a newer release exists than the manifest's `version` (the
#                  scheduled auto-update has not run yet) -> WARNING, not a
#                  failure: it is a fact about timing, not about a broken hash
#   no-digest      GitHub does not report a digest for that asset (older release
#                  assets) -> cannot judge, not a failure
#   not-github     the URL is not a github.com/<o>/<r>/releases/download/... one
#   unknown        the API did not answer (no network, rate limit, missing
#                  asset) — "do not know" is never "bad"
#
# NO jq. The runner's PATH is a frozen list (git, gnused, nodejs, wget, nix,
# python3, cacert) and jq is not in it; the auto-update workflow already parses
# JSON with python3 for the same reason. curl is on that PATH too.
#
# USAGE
#   scripts/check-hashes.sh [--quiet] [--fix] [bucket-dir]
#   GH_API_TOKEN=... scripts/check-hashes.sh     # lifts the 60 req/h limit
#
# --fix rewrites a stale `hash` to the digest GitHub serves for that asset, in
# place (tmp + rename, nothing else in the file changes). A re-uploaded asset
# under an unchanged tag is exactly the case the scheduled auto-update cannot
# see: it compares VERSIONS, so the hash stays stale forever and every install
# fails. With --fix the bot heals it itself; the exit code is 1 only when a
# stale hash could NOT be fixed (no digest, or the file did not carry the
# literal), so an unfixable manifest is still loud.
#
# EXIT: 0 nothing stale | 1 at least one stale-hash | 2 bad usage | 8 the walk
#       itself broke (no bucket dir, no python3, no curl)

set -u

quiet=0
fix=0
bucket="bucket"
while [ $# -gt 0 ]; do
  case "$1" in
    --quiet) quiet=1; shift ;;
    --fix)   fix=1; shift ;;
    -h|--help) sed -n '2,50p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "check-hashes: unknown flag '$1'" >&2; exit 2 ;;
    *) bucket="$1"; shift ;;
  esac
done

[ -d "$bucket" ] || { echo "check-hashes: no bucket directory: $bucket" >&2; exit 8; }
command -v curl >/dev/null 2>&1 || { echo "check-hashes: curl is required" >&2; exit 8; }
command -v python3 >/dev/null 2>&1 || { echo "check-hashes: python3 is required (jq is deliberately not used)" >&2; exit 8; }

api="https://api.github.com"
cache="${TMPDIR:-/tmp}/check-hashes.$$"
mkdir -p "$cache" || exit 8
trap 'rm -rf "$cache"' EXIT

auth=()
[ -n "${GH_API_TOKEN:-}" ] && auth=(-H "Authorization: token $GH_API_TOKEN")
accept=(-H "Accept: application/vnd.github+json")

# api_get <owner/repo> <suffix> — body on stdout; 22 when the request failed
# (rate limit, 404, network). The caller turns that into `unknown`.
api_get() {
  local repo="$1" suffix="$2" key out
  key=$(printf '%s' "$repo$suffix" | tr '/?&=' '____')
  out="$cache/$key.json"
  if [ ! -s "$out" ]; then
    if ! curl -fsSL --max-time 30 "${auth[@]}" "${accept[@]}" \
        "$api/repos/$repo/$suffix" -o "$out" 2>/dev/null; then
      rm -f "$out"
      return 22
    fi
  fi
  cat "$out"
}

# manifest_facts <file> — "<owner/repo>\t<tag>\t<asset>\t<hash>\t<version>\t<regex>"
# for the FIRST github URL that carries a hash. Empty when the manifest has no
# github release URL (not-github), in which case the caller prints the reason.
manifest_facts() {
  python3 - "$1" <<'PY'
import json, re, sys
try:
    m = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    print("PARSE\t\t\t\t\t")
    raise SystemExit(0)

url_re = re.compile(r"^https://github\.com/([^/]+/[^/]+)/releases/download/([^/]+)/([^/?#]+)$")

def pairs(node):
    """(url, hash) pairs from either the flat or the per-architecture form."""
    out = []
    if isinstance(node, dict) and "url" in node:
        out.append((node.get("url"), node.get("hash")))
    arch = node.get("architecture")
    if isinstance(arch, dict):
        for key in sorted(arch):
            entry = arch[key]
            if isinstance(entry, dict) and "url" in entry:
                out.append((entry.get("url"), entry.get("hash")))
    return out

found = None
# The active `url`/`architecture` first; `autoupdate` has no hash and is only
# a template, so a URL found there means "we cannot judge this one".
for url, h in pairs(m):
    if not isinstance(url, str):
        continue
    mt = url_re.match(url)
    if not mt:
        continue
    if isinstance(h, dict):        # hash: {mode: download} — not a literal
        h = ""
    found = (mt.group(1), mt.group(2), mt.group(3), h or "", str(m.get("version") or ""))
    break

if found is None:
    print("NOTGITHUB\t\t\t\t\t")
    raise SystemExit(0)

checkver = m.get("checkver") or {}
regex = checkver.get("regex") if isinstance(checkver, dict) else ""
if isinstance(regex, str) and regex:
    regex = regex.replace("\\", "\\\\").replace("\t", "\\t")
else:
    regex = ""
owner_repo, tag, asset, h, version = found
print("\t".join([owner_repo, tag, asset, h, version, regex]))
PY
}

# digest_of <json-file> <asset> — "sha256:<hex>" or empty
digest_of() {
  python3 - "$1" "$2" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    raise SystemExit(0)
found = False
for a in data.get("assets") or []:
    if a.get("name") == sys.argv[2]:
        found = True
        print(a.get("digest") or "nodigest")
        break
if not found:
    print("missing")
PY
}

# apply_fix <manifest> <old-hash> <new-hash> — rewrite the literal `"hash":
# "<old>"` in place. tmp + rename, so a crash cannot leave a half-written
# manifest; JSON is re-parsed before the rename to prove the result is valid.
# Prints "1" on success, "0" when the literal was not found exactly once.
apply_fix() {
  python3 - "$1" "$2" "$3" <<'PYEOF'
import json, os, sys, tempfile
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding="utf-8").read()
needle = '"hash": "%s"' % old
if text.count(needle) != 1:
    print(0)
    raise SystemExit(0)
updated = text.replace(needle, '"hash": "%s"' % new, 1)
try:
    json.loads(updated)
except Exception:
    print(0)
    raise SystemExit(0)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix=".hashfix.")
with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
    fh.write(updated)
os.replace(tmp, path)
print(1)
PYEOF
}

# latest_version <json-file> <regex> — the greatest version the tag list names
latest_version() {
  python3 - "$1" "$2" <<'PY'
import json, re, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    raise SystemExit(0)
tags = [r.get("tag_name", "") for r in data
        if isinstance(r, dict) and not r.get("prerelease") and not r.get("draft")]
if not tags:
    raise SystemExit(0)
pattern = sys.argv[2]
if pattern:
    try:
        rx = re.compile(pattern.encode().decode("unicode_escape"))
    except Exception:
        rx = None
    if rx is not None:
        found = []
        for t in tags:
            mt = rx.search(t)
            if mt:
                found.append(mt.group(1))
        if found:
            def key(v):
                return [int(p) if p.isdigit() else 0 for p in re.split(r"[^0-9]+", v) if p != ""]
            print(max(found, key=key))
            raise SystemExit(0)
def key(v):
    return [int(p) if p.isdigit() else 0 for p in re.split(r"[^0-9]+", v) if p != ""]
clean = [t.lstrip("v") for t in tags]
print(max(clean, key=key))
PY
}

stale_hash=0
checked=0
fixed_total=0
fixed_list=""
printf '%-28s %s\n' "manifest" "status"
for f in "$bucket"/*.json; do
  [ -f "$f" ] || continue
  name=$(basename "$f" .json)
  checked=$((checked + 1))

  facts=$(manifest_facts "$f")
  owner_repo=$(printf '%s' "$facts" | cut -f1)
  tag=$(printf '%s' "$facts" | cut -f2)
  asset=$(printf '%s' "$facts" | cut -f3)
  want=$(printf '%s' "$facts" | cut -f4)
  version=$(printf '%s' "$facts" | cut -f5)
  cxregex=$(printf '%s' "$facts" | cut -f6)

  case "$owner_repo" in
    NOTGITHUB) printf '%-28s %s\n' "$name" "not-github"; continue ;;
    PARSE)     printf '%-28s %s\n' "$name" "unknown"; continue ;;
    '')        printf '%-28s %s\n' "$name" "unknown"; continue ;;
  esac

  if ! body=$(api_get "$owner_repo" "releases/tags/$tag"); then
    printf '%-28s %s\n' "$name" "unknown (no API answer for $owner_repo@$tag)"
    continue
  fi
  printf '%s' "$body" > "$cache/rel.json"
  digest=$(digest_of "$cache/rel.json" "$asset")
  case "$digest" in
    missing)  printf '%-28s %s\n' "$name" "unknown (asset '$asset' is not in $tag)"; continue ;;
    nodigest) printf '%-28s %s\n' "$name" "no-digest (GitHub reports none for '$asset')"; continue ;;
    '')       printf '%-28s %s\n' "$name" "no-digest (GitHub reports none for '$asset')"; continue ;;
    sha256:*) digest=${digest#sha256:} ;;
  esac
  # A manifest written with the algorithm prefix is the same value: compare
  # the hex, not the spelling (portproxygui shipped with "sha256:…").
  want=${want#sha256:}

  fixed_note=""
  if [ -n "$want" ] && [ "$want" = "$digest" ]; then
    status="ok"
  elif [ -z "$want" ]; then
    status="no-digest (manifest has no literal hash)"
  elif [ "$fix" = "1" ]; then
    if [ "$(apply_fix "$f" "$want" "$digest")" = "1" ]; then
      status="ok"
      fixed_note="  fixed $name: $want -> $digest"
      fixed_total=$((fixed_total + 1))
      fixed_list="${fixed_list:+$fixed_list,}$name"
    else
      status="stale-hash (could not rewrite the literal)"
      stale_hash=$((stale_hash + 1))
    fi
  else
    status="stale-hash"
    stale_hash=$((stale_hash + 1))
  fi

  # A newer release than the manifest's version is a WARNING: the scheduled
  # auto-update may simply not have run yet.
  warn=""
  if body=$(api_get "$owner_repo" "releases?per_page=30"); then
    printf '%s' "$body" > "$cache/list.json"
    latest=$(latest_version "$cache/list.json" "$cxregex")
    if [ -n "$latest" ] && [ -n "$version" ]; then
      newer=$(python3 - "$version" "$latest" <<'PY'
import re, sys
def key(v):
    return [int(p) if p.isdigit() else 0 for p in re.split(r"[^0-9]+", v) if p != ""]
print(1 if key(sys.argv[2]) > key(sys.argv[1]) else 0)
PY
)
      [ "$newer" = "1" ] && warn=" [stale-version: $latest]"
    fi
  fi

  printf '%-28s %s%s\n' "$name" "$status" "$warn"
  [ -n "$fixed_note" ] && printf '%s\n' "$fixed_note"
done

if [ "$quiet" = "1" ]; then
  :
elif [ "$fix" = "1" ]; then
  printf '\n%d manifest(s) checked, %d hash(es) synced from the API digest, %d stale hash(es) left\n' \
    "$checked" "$fixed_total" "$stale_hash"
else
  printf '\n%d manifest(s) checked, %d stale hash(es)\n' "$checked" "$stale_hash"
fi
# A machine-readable list for the CI commit message; only when something moved.
[ -n "$fixed_list" ] && printf 'fixed-list: %s\n' "$fixed_list"
[ "$stale_hash" -eq 0 ]
