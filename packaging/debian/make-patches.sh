#!/usr/bin/env bash
# Writes the quilt patches of Valhalla's Debian source package: the changes of <head> over the
# upstream commit <base>, outside packaging/, sorted by valhalla-patches/topics.
# Usage: packaging/debian/make-patches.sh <base> <head> upstream|lmsr <output dir>
# The output dir receives <topic>.patch, each with its DEP-3 header, and the flavour's series.
# Fails on a changed hunk that no rule, or more than one, claims.
set -o errexit -o pipefail -o nounset

base=${1:?upstream base commit}
head=${2:?head commit}
flavour=${3:?flavour: upstream or lmsr}
out=${4:?output dir}
here=$(cd "$(dirname "$0")" && pwd)
src=$(git -C "$here" rev-parse --show-toplevel)
topics=$here/valhalla-patches
case $flavour in upstream | lmsr) ;; *) echo "unknown flavour: $flavour" >&2; exit 2 ;; esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
rm -f "$out"/*.patch "$out"/series

rules=$(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$topics/topics")

# every changed path needs a rule
git -C "$src" diff --name-only "$base" "$head" -- . ':!packaging' | while read -r path; do
  awk -v p="$path" '$3 == p {found = 1} END {exit !found}' <<<"$rules" \
    || { echo "$path: changed, but in no rule of $topics/topics" >&2; exit 1; }
done

# hunks into $work/<topic>.diff
awk '{print $3}' <<<"$rules" | sort -u | while read -r path; do
  file_rules=$(awk -v p="$path" '$3 == p {print $1 "\t" $4}' <<<"$rules")
  git -C "$src" diff --no-color --no-ext-diff "$base" "$head" -- "$path" \
    | awk -v rules="$file_rules" -v dir="$work" -v path="$path" '
      BEGIN { n = split(rules, r, "\n"); for (i = 1; i <= n; i++) { split(r[i], f, "\t"); topic[i] = f[1]; re[i] = f[2] } }
      function flush(   i, m, t) {
        if (hunk == "") return
        m = 0
        for (i = 1; i <= n; i++) if (re[i] == "" || changed ~ re[i]) { m++; t = topic[i] }
        if (m != 1) { printf "%s: a hunk follows %d rules:\n%s", path, m, hunk > "/dev/stderr"; failed = 1; exit 1 }
        if (!(t in started)) { printf "%s", header >> (dir "/" t ".diff"); started[t] = 1 }
        printf "%s", hunk >> (dir "/" t ".diff")
        hunk = ""; changed = ""
      }
      /^@@/ { flush(); hunk = $0 "\n"; next }
      hunk != "" { hunk = hunk $0 "\n"; if (/^[-+]/) changed = changed substr($0, 2) "\n"; next }
      { header = header $0 "\n" }
      END { if (!failed) flush() }'
done

# each patch, rewritten against <base> in a scratch index so that its line numbers are exact
awk -v fl="$flavour" '{n = split($2, f, ","); for (i = 1; i <= n; i++) if (f[i] == fl) print $1}' \
  <<<"$rules" | awk '!seen[$0]++' | while read -r topic; do
  [ -s "$work/$topic.diff" ] || continue
  paths=$(awk -v t="$topic" '$1 == t {print $3}' <<<"$rules")
  # shellcheck disable=SC2086
  author=$(git -C "$src" log -1 --format='%an <%ae>%n%cs' "$base..$head" -- $paths)
  export GIT_INDEX_FILE=$work/index
  git -C "$src" read-tree "$base"
  git -C "$src" apply --cached "$work/$topic.diff"
  {
    cat "$topics/$topic.dep3"
    printf 'Author: %s\nLast-Update: %s\n---\n' "$(head -1 <<<"$author")" "$(tail -1 <<<"$author")"
    git -C "$src" diff --cached --no-color --no-ext-diff "$base"
  } > "$out/$topic.patch"
  unset GIT_INDEX_FILE
  echo "$topic.patch" >> "$out/series"
done
touch "$out/series"
