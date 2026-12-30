#!/bin/zsh -f

set -eu

fail() {
    print -ru2 -- "full-build.sh: $1"
    exit 1
}

usage() {
    print -ru2 -- "Usage: ${0:t} <websnapshot-dir> <websnapshot-crypto-dir> [debug|debub|debug-clean|release|release-clean|clean]"
    exit 2
}

# Normalize the two entries so that order, spacing and line endings do not matter.
read_versions() {
    local file=$1 line='' key
    local entry='^[[:space:]]*(websnapshot|websnapshot-crypto)[[:space:]]*:[[:space:]]*([^[:space:]:]+)[[:space:]]*$'
    local -A versions=()

    [[ -f $file && -r $file ]] || fail "Cannot read $file"
    while IFS= read -r line || [[ -n $line ]]; do
        [[ -z ${line//[[:space:]]/} ]] && continue
        [[ $line =~ $entry ]] || fail "Invalid entry in $file: $line"
        key=${match[1]}
        [[ -z ${versions[$key]-} ]] || fail "Duplicate $key in $file"
        versions[$key]=${match[2]}
    done < "$file"

    for key in websnapshot websnapshot-crypto; do
        [[ -n ${versions[$key]-} ]] || fail "Missing $key in $file"
    done
    print -r -- "websnapshot: ${versions[websnapshot]}, websnapshot-crypto: ${versions[websnapshot-crypto]}"
}

(( $# == 2 || $# == 3 )) || usage
mode=${3-debug}
case "$mode" in
    debug|debug-clean|release|release-clean|clean) ;;
    debub) mode=debug ;;
    *) usage ;;
esac

[[ -d $1 ]] || fail "WebSnapshot directory not found: $1"
[[ -d $2 ]] || fail "WebSnapshotCrypto directory not found: $2"
app_dir=${1:A}
crypto_dir=${2:A}

# On case-insensitive volumes, ./websnapshot can name the WebSnapshot source folder.
if [[ ! -f "$app_dir/WebSnapshot.xcodeproj/project.pbxproj" &&
      "$app_dir" -ef "${app_dir:h}/WebSnapshot" &&
      -f "${app_dir:h}/WebSnapshot.xcodeproj/project.pbxproj" ]]; then
    app_dir=${app_dir:h}
fi

build_script="$app_dir/build.sh"
project="$app_dir/WebSnapshot.xcodeproj/project.pbxproj"
manifest="$crypto_dir/WebSnapshotCrypto/Package.swift"

[[ -f $build_script && -r $build_script ]] || fail "Cannot read $build_script"
[[ -f $project && -r $project ]] || fail "Cannot read $project"
[[ -f $manifest && -r $manifest ]] || fail "Cannot read $manifest"

app_versions=$(read_versions "$app_dir/version.txt")
crypto_versions=$(read_versions "$crypto_dir/version.txt")
if [[ $app_versions != "$crypto_versions" ]]; then
    print -ru2 -- "Version mismatch:"
    print -ru2 -- "  $app_dir/version.txt: $app_versions"
    print -ru2 -- "  $crypto_dir/version.txt: $crypto_versions"
    exit 1
fi

# Xcode resolves this local package relative to the WebSnapshot project.
[[ $(<"$project") == *'relativePath = "../websnapshot-crypto/WebSnapshotCrypto";'* ]] ||
    fail "Expected local WebSnapshotCrypto reference not found in $project"

expected_dir="${app_dir:h}/websnapshot-crypto"
if [[ ! -e $expected_dir && ! -L $expected_dir ]]; then
    /bin/ln -s "$crypto_dir" "$expected_dir"
    print -r -- "Created link: $expected_dir -> $crypto_dir"
fi
[[ $expected_dir -ef $crypto_dir ]] ||
    fail "Cannot use $crypto_dir because $expected_dir already exists and points elsewhere."

print -r -- "WebSnapshot and WebSnapshotInstaller: $mode ($app_versions)"
exec /bin/zsh -f "$build_script" "$mode"
