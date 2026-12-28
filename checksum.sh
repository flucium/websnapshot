#!/bin/zsh

set -eu

fail() {
    print -ru2 -- "checksum.sh: $1"
    exit 1
}

if (( $# != 0 )); then
    print -ru2 -- "Usage: zsh ${0:t}"
    exit 2
fi

app_dir=${0:A:h}
version_file="$app_dir/version.txt"
[[ -f $version_file && -r $version_file ]] || fail "Cannot read $version_file"

version=''
key='^[[:space:]]*websnapshot[[:space:]]*:'
entry="$key"'[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+)[[:space:]]*$'
while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ $key ]] || continue
    [[ -z $version ]] || fail "Duplicate websnapshot in $version_file"
    [[ $line =~ $entry ]] || fail "Invalid websnapshot version in $version_file"
    version=${match[1]}
done < "$version_file"
[[ -n $version ]] || fail "Missing websnapshot in $version_file"

archive="$app_dir/websnapshot-${version}-aarch64-macos.tar.gz"
[[ -f $archive && -r $archive ]] || fail "Cannot read $archive"

result=$(/usr/bin/shasum -a 256 -b < "$archive") || fail "Cannot hash $archive"

printf 'WebSnapshot %s\n\nSHA-256\n' "$version"
printf '\n%s\n%s\n' "${archive:t}" "${result%% *}"
