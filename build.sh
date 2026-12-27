#!/bin/zsh

set -eu

usage() {
    print -u2 "Usage: zsh ${0:t} [debug|debug-clean|release|release-clean|clean]"
    exit 1
}

(( $# <= 1 )) || usage
case "${1:-debug}" in
    debug)         configuration=Debug;   actions=(build) ;;
    debug-clean)   configuration=Debug;   actions=(clean build) ;;
    release)       configuration=Release; actions=(build) ;;
    release-clean) configuration=Release; actions=(clean build) ;;
    clean)         configuration=Debug;   actions=(clean) ;;
    *)             usage ;;
esac

build_settings=()
if [[ $configuration == Release ]]; then
    build_settings=(
        DEPLOYMENT_POSTPROCESSING=YES
        STRIP_INSTALLED_PRODUCT=YES
        STRIP_STYLE=non-global
    )
fi

exec xcodebuild \
    -project "${0:A:h}/WebSnapshot.xcodeproj" \
    -scheme WebSnapshot \
    -configuration "$configuration" \
    -destination 'platform=macOS' \
    "${build_settings[@]}" \
    "${actions[@]}"
