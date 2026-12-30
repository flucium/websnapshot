#!/bin/zsh

set -eu
setopt PIPE_FAIL NO_CLOBBER

fail() {
    print -ru2 -- "package-release.sh: $1"
    exit 1
}

# Match full-build.sh's two-entry format. Only the app version goes in paths.
read_app_version() {
    local file=$1 line='' key
    local entry='^[[:space:]]*(websnapshot|websnapshot-crypto)[[:space:]]*:[[:space:]]*([^[:space:]:]+)[[:space:]]*$'
    local release_version='^[0-9]+\.[0-9]+\.[0-9]+$'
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
    [[ ${versions[websnapshot]} =~ $release_version ]] ||
        fail "Expected websnapshot: X.X.X in $file"
    print -r -- "${versions[websnapshot]}"
}

# Read a key path from xcodebuild's JSON without creating a settings file.
setting() {
    print -r -- "$build_settings" | /usr/bin/plutil -extract "$1" raw -o - -
}

if (( $# != 0 )); then
    print -ru2 -- "Usage: zsh ${0:t}"
    exit 2
fi

app_dir=${0:A:h}
version=$(read_app_version "$app_dir/version.txt")
package_name="websnapshot-${version}-aarch64-macos"
package_dir="$app_dir/$package_name"
archive="$package_dir.tar.gz"

for output in "$package_dir" "$archive"; do
    [[ ! -e $output && ! -L $output ]] || fail "Already exists: $output"
done
for license in "$app_dir/LICENSE" "$app_dir/LICENSE_THIRDPARTY"; do
    [[ -f $license && -r $license ]] || fail "Cannot read $license"
done

# Check both products before creating any output. Never build or clean here.
apps=()
required_files=("$package_name/LICENSE" "$package_name/LICENSE_THIRDPARTY")
for scheme in WebSnapshot WebSnapshotInstaller; do
    build_settings=$(/usr/bin/xcodebuild \
        -project "$app_dir/WebSnapshot.xcodeproj" \
        -scheme "$scheme" \
        -configuration Release \
        -destination 'platform=macOS' \
        -disableAutomaticPackageResolution -skipPackageUpdates \
        DEPLOYMENT_POSTPROCESSING=YES \
        STRIP_INSTALLED_PRODUCT=YES \
        STRIP_STYLE=non-global \
        -showBuildSettings -json) || fail "Cannot obtain Release build settings for $scheme"

    # The WebSnapshot scheme also includes the Safari extension. Target order is not fixed.
    target_key=''
    idx=0
    while target=$(setting "$idx.target" 2>/dev/null); do
        if [[ $target == "$scheme" ]]; then
            [[ -z $target_key ]] || fail "Multiple $scheme targets in build settings"
            target_key="$idx.buildSettings"
        fi
        (( ++idx ))
    done
    [[ -n $target_key ]] || fail "No $scheme target in build settings"

    configuration=$(setting "$target_key.CONFIGURATION") || fail "Missing CONFIGURATION"
    build_dir=$(setting "$target_key.TARGET_BUILD_DIR") || fail "Missing TARGET_BUILD_DIR"
    product=$(setting "$target_key.FULL_PRODUCT_NAME") || fail "Missing FULL_PRODUCT_NAME"
    executable=$(setting "$target_key.EXECUTABLE_PATH") || fail "Missing EXECUTABLE_PATH"
    [[ $configuration == Release && $build_dir == /* && $product == "$scheme.app" ]] ||
        fail "Unexpected build product: $configuration $build_dir/$product"
    [[ ${executable:h} == "$product/Contents/MacOS" ]] || fail "Unexpected executable: $executable"

    app="$build_dir/$product"
    binary="$build_dir/$executable"
    plist="$app/Contents/Info.plist"
    [[ -d $app ]] || fail "Release app not found: $app"
    [[ -f $binary && -x $binary ]] || fail "Missing or non-executable file: $binary"
    app_version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$plist") ||
        fail "Cannot read CFBundleShortVersionString from $plist"

    # The installer has its own version, independent of version.txt.
    expected_version=$version
    if [[ $scheme == WebSnapshotInstaller ]]; then
        expected_version=$(setting "$target_key.MARKETING_VERSION") || fail "Missing MARKETING_VERSION for $scheme"
    fi
    [[ -n $expected_version && $app_version == "$expected_version" ]] ||
        fail "Version mismatch: expected $expected_version, $product has $app_version"
    /usr/bin/lipo "$binary" -verify_arch arm64 || fail "Cannot verify arm64 support: $binary"

    print -r -- "Packaging $app ($app_version)"
    apps+=("$app")
    required_files+=("$package_name/$product/Contents/Info.plist" "$package_name/$executable")
done

/bin/mkdir "$package_dir" || fail "Cannot create $package_dir"
package_dir_id=$(/usr/bin/stat -f '%d:%i' "$package_dir") || fail "Cannot identify $package_dir"
for app in "${apps[@]}"; do
    /usr/bin/ditto "$app" "$package_dir/${app:t}" || fail "Cannot copy ${app:t}"
done
/bin/cp "$app_dir/LICENSE" "$app_dir/LICENSE_THIRDPARTY" "$package_dir/" ||
    fail "Cannot copy license files"

# Keep tar's block padding inside the gzip stream.
COPYFILE_DISABLE=1 /usr/bin/tar -cf - --exclude '._*' -C "$app_dir" "$package_name" |
    /usr/bin/gzip -c > "$archive" ||
    fail "Cannot create $archive"

/usr/bin/gzip -t "$archive" || fail "Invalid gzip stream: $archive"
/usr/bin/tar -tzf "$archive" "${required_files[@]}" > /dev/null ||
    fail "Cannot verify required files in $archive"

print -r -- "Created: $package_dir"
print -r -- "Verified: $archive"

if [[ ! -t 0 ]]; then
    print -r -- "No interactive terminal. Kept: $package_dir"
    exit 0
fi

print -ru2 -- "Directory: $package_dir"
print -nru2 -- "Move this directory and all its files and subdirectories to the Trash? [y/N] "
if ! IFS= read -r answer || [[ ${answer:l} != y && ${answer:l} != yes ]]; then
    print -r -- "Kept: $package_dir"
    exit 0
fi

# Only move the directory created by this run, even if the path changed while waiting.
[[ -d $package_dir && ! -L $package_dir && ${package_dir:A} == "$package_dir" ]] ||
    fail "Directory path changed: $package_dir"
current_id=$(/usr/bin/stat -f '%d:%i' "$package_dir") || fail "Cannot identify $package_dir"
[[ -n $package_dir_id && $current_id == "$package_dir_id" ]] ||
    fail "Directory was replaced: $package_dir"
[[ -f $archive && ! -L $archive ]] || fail "Verified archive no longer available: $archive"
/usr/bin/trash "$package_dir" || fail "Cannot move to Trash: $package_dir"
print -r -- "Moved to Trash: $package_dir"
