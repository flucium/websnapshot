#!/bin/zsh

set -eu
setopt PIPE_FAIL NO_CLOBBER

fail() {
    print -ru2 -- "package-installer.sh: $1"
    exit 1
}

if (( $# != 0 )); then
    print -ru2 -- "Usage: zsh ${0:t}"
    exit 2
fi

app_dir=${0:A:h}
work_dir=$(/usr/bin/mktemp -d "$app_dir/.package-installer.XXXXXXXX") ||
    fail "Cannot create temporary directory"
trap '/bin/rm -rf "$work_dir"' EXIT

# Isolate this build from the products used by package-release.sh.
/usr/bin/xcodebuild \
    -project "$app_dir/WebSnapshot.xcodeproj" \
    -scheme WebSnapshotInstaller \
    -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    CONFIGURATION_BUILD_DIR="$work_dir/Release" \
    ARCHS=arm64 \
    DEPLOYMENT_POSTPROCESSING=YES \
    STRIP_INSTALLED_PRODUCT=YES \
    STRIP_STYLE=non-global \
    build

product=WebSnapshotInstaller.app
app="$work_dir/Release/$product"
executable="$product/Contents/MacOS/WebSnapshotInstaller"
binary="$work_dir/Release/$executable"
[[ -f $binary && -x $binary ]] || fail "Missing or non-executable file: $binary"
/usr/bin/lipo "$binary" -verify_arch arm64 || fail "Cannot verify arm64 support: $binary"

# Use the installer's own release version, independent of WebSnapshot's version.txt.
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist") ||
    fail "Cannot read the installer version"
release_version='^[0-9]+\.[0-9]+\.[0-9]+$'
[[ $version =~ $release_version ]] || fail "Invalid installer version: $version"
package_name="websnapshot-installer-${version}-aarch64-macos"
package_dir="$work_dir/$package_name"
archive="$app_dir/$package_name.tar.gz"
[[ ! -e $archive && ! -L $archive ]] || fail "Already exists: $archive"

/bin/mkdir "$package_dir"
/bin/mv "$app" "$package_dir/"
/bin/cp "$app_dir/LICENSE" "$app_dir/LICENSE_THIRDPARTY" "$package_dir/"

# Publish only a complete, verified archive.
temp_archive="$package_dir.tar.gz"
COPYFILE_DISABLE=1 /usr/bin/tar -cf - --exclude '._*' -C "$work_dir" "$package_name" |
    /usr/bin/gzip -c > "$temp_archive" ||
    fail "Cannot create $archive"
/usr/bin/gzip -t "$temp_archive" || fail "Invalid gzip stream"
/usr/bin/tar -tzf "$temp_archive" \
    "$package_name/$product/Contents/Info.plist" "$package_name/$executable" \
    "$package_name/LICENSE" "$package_name/LICENSE_THIRDPARTY" > /dev/null ||
    fail "Cannot verify required files in $archive"

/bin/mv -n "$temp_archive" "$archive"
[[ ! -e $temp_archive ]] || fail "Already exists: $archive"
print -r -- "Verified: $archive"
