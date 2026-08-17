#!/usr/bin/env bash

set -Eeuo pipefail

readonly SOURCE_TAG='v0.27.3'
readonly APP_VERSION='0.27.3'
readonly BUILD_CHANNEL='stable'
readonly NATIVE_TARGET='arm64'
readonly NATIVE_ABI='arm64-v8a'
readonly ANDROID_API='36'
readonly BUILD_TOOLS_VERSION='36.0.0'
readonly RUST_TOOLCHAIN='1.96.0'

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(git -C "$SCRIPT_DIR/.." rev-parse --show-toplevel 2>/dev/null)" || {
  printf '%s\n' 'error: this script must be run from the AFFiNE Git checkout' >&2
  exit 1
}
readonly SCRIPT_DIR PROJECT_ROOT

readonly ANDROID_PACKAGE_DIR="$PROJECT_ROOT/packages/frontend/apps/android"
readonly ANDROID_PROJECT_DIR="$ANDROID_PACKAGE_DIR/App"
readonly ANDROID_APP_DIR="$ANDROID_PROJECT_DIR/app"
readonly LOCAL_PROPERTIES="$ANDROID_PROJECT_DIR/local.properties"
readonly DIST_DIR="$ANDROID_PACKAGE_DIR/dist"
readonly YARN_RELEASE="$PROJECT_ROOT/.yarn/releases/yarn-4.13.0.cjs"
readonly OUTPUT_DIR="$ANDROID_PROJECT_DIR/output"
readonly OUTPUT_NAME="AFFiNE-${SOURCE_TAG}-${BUILD_CHANNEL}-${NATIVE_ABI}-no-gms-release.apk"
readonly FINAL_APK="$OUTPUT_DIR/$OUTPUT_NAME"

usage() {
  cat <<EOF
Usage: $(basename "$0")

Builds and locally signs the no-GMS AFFiNE ${SOURCE_TAG} Android release:
  channel:      ${BUILD_CHANNEL} (AFFiNE Cloud at https://app.affine.pro)
  architecture: ${NATIVE_ABI}
  build type:   release (R8/minification enabled)
  output:       ${FINAL_APK}

Signing inputs:
  AFFINE_ANDROID_KEYSTORE_PATH           optional; defaults to
                                          ${ANDROID_PACKAGE_DIR}/affine.keystore
  AFFINE_ANDROID_KEYSTORE_ALIAS          optional; defaults to key0
  AFFINE_ANDROID_KEYSTORE_PASSWORD       prompted when omitted in a terminal
  AFFINE_ANDROID_KEYSTORE_ALIAS_PASSWORD prompted when omitted in a terminal

The script installs JavaScript dependencies, but it does not install JDK,
Android SDK/NDK, Node, Rust, or other host tools.
EOF
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

notice() {
  printf '\n==> %s\n' "$*"
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

read_property() {
  local key="$1"
  awk -v key="$key" '
    index($0, key "=") == 1 { value = substr($0, length(key) + 2) }
    END { print value }
  ' "$LOCAL_PROPERTIES"
}

prompt_secret() {
  local variable_name="$1"
  local prompt="$2"
  local value

  if [[ -n "${!variable_name:-}" ]]; then
    export "$variable_name"
    return
  fi
  [[ -t 0 ]] || die "$variable_name must be set for a non-interactive build"
  read -r -s -p "$prompt" value
  printf '\n'
  [[ -n "$value" ]] || die "$variable_name cannot be empty"
  printf -v "$variable_name" '%s' "$value"
  export "$variable_name"
}

[[ $# -le 1 ]] || {
  usage >&2
  die 'this script does not accept positional arguments'
}
case "${1:-}" in
  '') ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    die "unknown argument: $1"
    ;;
esac

for command_name in awk find git python3 readlink rg sha256sum sort unzip; do
  require_command "$command_name"
done

cd "$PROJECT_ROOT"

notice "Checking ${SOURCE_TAG} source and no-GMS patch"
expected_commit="$(git rev-parse --verify "refs/tags/${SOURCE_TAG}^{commit}")" || \
  die "Git tag ${SOURCE_TAG} is missing"
current_commit="$(git rev-parse --verify HEAD)"
[[ "$current_commit" == "$expected_commit" ]] || \
  die "HEAD is not ${SOURCE_TAG} (expected ${expected_commit}, found ${current_commit})"
git diff --check
[[ -z "$(git diff --name-only --diff-filter=U)" ]] || \
  die 'the working tree contains unresolved merge conflicts'

readonly NO_GMS_PATTERN='firebase|crashlytics|google-services|com\.google\.android\.gms'
if rg -n -i "$NO_GMS_PATTERN" \
  "$ANDROID_PROJECT_DIR/build.gradle" \
  "$ANDROID_APP_DIR/build.gradle" \
  "$ANDROID_PROJECT_DIR/gradle/libs.versions.toml" \
  "$ANDROID_APP_DIR/src/main/java"; then
  die 'Google Mobile Services references remain in Android build or runtime sources'
fi
google_services_file="$(
  find "$ANDROID_APP_DIR" -path '*/build' -prune -o \
    -name google-services.json -print -quit
)"
[[ -z "$google_services_file" ]] || \
  die "Google Services configuration must not be present: $google_services_file"

readonly CLOUD_CONFIG="$PROJECT_ROOT/packages/frontend/core/src/modules/cloud/constant.ts"
rg -Fq "BUILD_CONFIG.appBuildType === 'stable'" "$CLOUD_CONFIG" || \
  die 'stable AFFiNE Cloud configuration is missing'
rg -Fq "'https://app.affine.pro'" "$CLOUD_CONFIG" || \
  die 'stable AFFiNE Cloud endpoint is missing'

notice 'Checking Node and repository Yarn'
[[ -f "$YARN_RELEASE" ]] || die "repository Yarn release not found: $YARN_RELEASE"
node_version="$(tr -d '[:space:]' < "$PROJECT_ROOT/.nvmrc")"
declare -a NODE_RUNNER
if command -v node >/dev/null 2>&1 && [[ "$(node --version)" == "v${node_version}" ]]; then
  NODE_RUNNER=(node)
else
  fnm_command="$(command -v fnm 2>/dev/null || true)"
  if [[ -z "$fnm_command" && -x "$HOME/.local/share/fnm/fnm" ]]; then
    fnm_command="$HOME/.local/share/fnm/fnm"
  fi
  [[ -n "$fnm_command" ]] || \
    die "Node ${node_version} is not active and fnm was not found"
  NODE_RUNNER=("$fnm_command" exec --using "$node_version" node)
fi
[[ "$("${NODE_RUNNER[@]}" --version)" == "v${node_version}" ]] || \
  die "failed to select Node ${node_version}"

run_yarn() {
  "${NODE_RUNNER[@]}" "$YARN_RELEASE" "$@"
}

notice 'Checking JDK 21'
if [[ -z "${JAVA_HOME:-}" && -x "$HOME/.sdkman/candidates/java/current/bin/java" ]]; then
  JAVA_HOME="$(readlink -f "$HOME/.sdkman/candidates/java/current")"
  export JAVA_HOME
fi
[[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/java" ]] || \
  die 'JAVA_HOME must point to a JDK 21 installation'
java_version="$({ "$JAVA_HOME/bin/java" -version; } 2>&1 | awk -F '"' '/version/ { print $2; exit }')"
[[ "$java_version" == 21.* ]] || die "JDK 21 is required; found ${java_version:-unknown}"
export PATH="$JAVA_HOME/bin:$PATH"

notice 'Checking Android SDK, Build Tools, and NDK'
[[ -f "$LOCAL_PROPERTIES" ]] || \
  die "missing $LOCAL_PROPERTIES; configure sdk.dir and Rust commands first"
sdk_dir="$(read_property sdk.dir)"
[[ -n "$sdk_dir" ]] || die "sdk.dir is missing from $LOCAL_PROPERTIES"
if [[ -z "${ANDROID_HOME:-}" ]]; then
  ANDROID_HOME="$sdk_dir"
  export ANDROID_HOME
fi
[[ -d "$ANDROID_HOME" ]] || die "Android SDK not found: $ANDROID_HOME"
[[ "$(readlink -f "$ANDROID_HOME")" == "$(readlink -f "$sdk_dir")" ]] || \
  die "ANDROID_HOME and sdk.dir refer to different SDK installations"
[[ -d "$ANDROID_HOME/platforms/android-${ANDROID_API}" ]] || \
  die "Android platform ${ANDROID_API} is not installed"

build_tools_dir="$ANDROID_HOME/build-tools/$BUILD_TOOLS_VERSION"
[[ -x "$build_tools_dir/aapt2" ]] || \
  die "Android Build Tools ${BUILD_TOOLS_VERSION} is not installed"
for android_tool in apksigner zipalign; do
  [[ -x "$build_tools_dir/$android_tool" ]] || \
    die "missing Android build tool: $build_tools_dir/$android_tool"
done
[[ -x "$ANDROID_HOME/cmdline-tools/latest/bin/apkanalyzer" ]] || \
  die 'apkanalyzer is missing from Android command-line tools'

mapfile -t installed_ndks < <(
  find "$ANDROID_HOME/ndk" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort
)
[[ ${#installed_ndks[@]} -eq 1 ]] || \
  die "install exactly one stable NDK; found ${#installed_ndks[@]} under $ANDROID_HOME/ndk"
ANDROID_NDK_HOME="$ANDROID_HOME/ndk/${installed_ndks[0]}"
ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
export ANDROID_NDK_HOME ANDROID_NDK_ROOT
export PATH="$build_tools_dir:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"

notice "Checking Rust ${RUST_TOOLCHAIN} and Android arm64 target"
cargo_command="$(read_property rust.cargoCommand)"
rustc_command="$(read_property rust.rustcCommand)"
[[ -x "$cargo_command" ]] || die "Cargo command is not executable: $cargo_command"
[[ -x "$rustc_command" ]] || die "rustc command is not executable: $rustc_command"
[[ "$("$cargo_command" --version | awk '{ print $2 }')" == "$RUST_TOOLCHAIN" ]] || \
  die "Cargo ${RUST_TOOLCHAIN} is required"
[[ "$("$rustc_command" --version | awk '{ print $2 }')" == "$RUST_TOOLCHAIN" ]] || \
  die "rustc ${RUST_TOOLCHAIN} is required"
rustup_command="$(dirname "$cargo_command")/rustup"
[[ -x "$rustup_command" ]] || die "rustup not found beside Cargo: $rustup_command"
"$rustup_command" target list --toolchain "$RUST_TOOLCHAIN" --installed | \
  rg -Fxq 'aarch64-linux-android' || \
  die "Rust target aarch64-linux-android is not installed for ${RUST_TOOLCHAIN}"

readonly GRADLE_WRAPPER="$ANDROID_PROJECT_DIR/gradlew"
[[ -x "$GRADLE_WRAPPER" ]] || die "Gradle wrapper is not executable: $GRADLE_WRAPPER"
rg -Fq 'gradle-8.14.3-all.zip' \
  "$ANDROID_PROJECT_DIR/gradle/wrapper/gradle-wrapper.properties" || \
  die 'the Android project is not pinned to Gradle 8.14.3'

keystore_path="${AFFINE_ANDROID_KEYSTORE_PATH:-$ANDROID_PACKAGE_DIR/affine.keystore}"
if [[ "$keystore_path" != /* ]]; then
  keystore_path="$PROJECT_ROOT/$keystore_path"
fi
keystore_alias="${AFFINE_ANDROID_KEYSTORE_ALIAS:-key0}"
[[ -f "$keystore_path" ]] || {
  printf '%s\n' \
    "Create a private signing keystore first:" \
    "  $JAVA_HOME/bin/keytool -genkeypair -v \\" \
    "    -storetype PKCS12 -keystore $keystore_path \\" \
    "    -alias $keystore_alias -keyalg RSA -keysize 4096 -validity 3650"
  die "signing keystore not found: $keystore_path"
}
prompt_secret AFFINE_ANDROID_KEYSTORE_PASSWORD 'Keystore password: '
prompt_secret AFFINE_ANDROID_KEYSTORE_ALIAS_PASSWORD 'Key alias password: '

"$JAVA_HOME/bin/keytool" -list -v \
  -keystore "$keystore_path" \
  -alias "$keystore_alias" \
  -storepass:env AFFINE_ANDROID_KEYSTORE_PASSWORD >/dev/null || \
  die "cannot open alias $keystore_alias in $keystore_path"

export AFFINE_VERSION="$APP_VERSION"
export VERSION_NAME="$APP_VERSION"
export BUILD_TYPE="$BUILD_CHANNEL"
export NODE_ENV='production'
export PUBLIC_PATH='/'
export AFFINE_ANDROID_NATIVE_TARGET="$NATIVE_TARGET"
unset CAP_SERVER_URL

notice 'Installing immutable JavaScript dependencies'
run_yarn install --immutable --inline-builds

notice "Building ${BUILD_CHANNEL} web assets for AFFiNE Cloud"
run_yarn affine @affine/android build
[[ -f "$DIST_DIR/index.html" ]] || die 'Android web bundle was not generated'
[[ -f "$DIST_DIR/js/nbstore-${APP_VERSION}.worker.js" ]] || \
  die "web bundle does not identify as version ${APP_VERSION}"
rg -Fq 'https://app.affine.pro' "$DIST_DIR/index.html" || \
  die 'stable AFFiNE Cloud endpoint is missing from the web bundle'
if rg -Fq --glob '!*.map' 'https://affine.fail' "$DIST_DIR"; then
  die 'canary AFFiNE Cloud endpoint leaked into the stable web bundle'
fi

notice 'Syncing the web bundle into the Android project'
run_yarn workspace @affine/android cap sync
readonly GENERATED_CAP_CONFIG="$ANDROID_APP_DIR/src/main/assets/capacitor.config.json"
rg -q '"affineVersion"[[:space:]]*:[[:space:]]*"0\.27\.3"' \
  "$GENERATED_CAP_CONFIG" || \
  die 'Capacitor did not embed affineVersion 0.27.3'

notice "Assembling unsigned ${BUILD_CHANNEL} release APK for ${NATIVE_ABI}"
(
  cd "$ANDROID_PROJECT_DIR"
  "$GRADLE_WRAPPER" :app:assembleStableRelease --no-daemon --stacktrace
)

readonly UNSIGNED_APK="$ANDROID_APP_DIR/build/outputs/apk/stable/release/app-stable-release-unsigned.apk"
[[ -s "$UNSIGNED_APK" ]] || die "Gradle did not produce the expected APK: $UNSIGNED_APK"

notice 'Aligning and signing the release APK'
mkdir -p "$OUTPUT_DIR"
signing_temp_dir="$(mktemp -d "$OUTPUT_DIR/.signing.XXXXXX")"
aligned_apk="$signing_temp_dir/aligned.apk"
signed_apk="$signing_temp_dir/signed.apk"
cleanup() {
  rm -f -- "$aligned_apk" "$signed_apk"
  rmdir -- "$signing_temp_dir" 2>/dev/null || true
}
trap cleanup EXIT

"$build_tools_dir/zipalign" -f -P 16 4 "$UNSIGNED_APK" "$aligned_apk"
"$build_tools_dir/apksigner" sign \
  --ks "$keystore_path" \
  --ks-key-alias "$keystore_alias" \
  --ks-pass env:AFFINE_ANDROID_KEYSTORE_PASSWORD \
  --key-pass env:AFFINE_ANDROID_KEYSTORE_ALIAS_PASSWORD \
  --out "$signed_apk" \
  "$aligned_apk"
"$build_tools_dir/apksigner" verify --verbose --print-certs "$signed_apk"
"$build_tools_dir/zipalign" -c -P 16 4 "$signed_apk" >/dev/null
mv -f -- "$signed_apk" "$FINAL_APK"
unset AFFINE_ANDROID_KEYSTORE_PASSWORD AFFINE_ANDROID_KEYSTORE_ALIAS_PASSWORD

notice 'Verifying package, version, ABI, cloud login route, and no-GMS result'
badging="$("$build_tools_dir/aapt2" dump badging "$FINAL_APK")"
rg -q "package: name='app\.affine\.pro'.*versionName='${APP_VERSION}'" <<<"$badging" || \
  die 'final APK has the wrong application ID or version'
rg -Fq "native-code: '${NATIVE_ABI}'" <<<"$badging" || \
  die "final APK does not advertise only ${NATIVE_ABI} native code"
if rg -Fq 'application-debuggable' <<<"$badging"; then
  die 'final APK is unexpectedly debuggable'
fi

mapfile -t packaged_abis < <(
  unzip -Z1 "$FINAL_APK" | \
    awk -F/ '$1 == "lib" && NF >= 3 { print $2 }' | \
    sort -u
)
[[ ${#packaged_abis[@]} -eq 1 && "${packaged_abis[0]}" == "$NATIVE_ABI" ]] || \
  die "final APK contains unexpected native ABIs: ${packaged_abis[*]:-none}"

manifest_xml="$("$ANDROID_HOME/cmdline-tools/latest/bin/apkanalyzer" manifest print "$FINAL_APK")"
rg -q 'android:scheme="affine"' <<<"$manifest_xml" || \
  die 'AFFiNE OAuth callback scheme is missing from the final APK'
rg -q 'android:host="authentication"' <<<"$manifest_xml" || \
  die 'AFFiNE OAuth callback host is missing from the final APK'

if "$ANDROID_HOME/cmdline-tools/latest/bin/apkanalyzer" dex packages "$FINAL_APK" | \
  rg -i "$NO_GMS_PATTERN"; then
  die 'Google Mobile Services code was found in the final APK'
fi

apk_index_html="$(unzip -p "$FINAL_APK" assets/public/index.html)"
rg -Fq 'https://app.affine.pro' <<<"$apk_index_html" || \
  die 'final APK is missing the stable AFFiNE Cloud endpoint'
if rg -Fq 'https://affine.fail' <<<"$apk_index_html"; then
  die 'final APK contains the canary AFFiNE Cloud endpoint'
fi

apk_sha256="$(sha256sum "$FINAL_APK" | awk '{ print $1 }')"
printf '%s  %s\n' "$apk_sha256" "$OUTPUT_NAME" > "$FINAL_APK.sha256"

notice 'Build complete'
printf 'APK:    %s\n' "$FINAL_APK"
printf 'SHA256: %s\n' "$apk_sha256"
printf 'Source: %s (%s)\n' "$SOURCE_TAG" "$current_commit"
printf 'Cloud:  https://app.affine.pro\n'
printf 'ABI:    %s\n' "$NATIVE_ABI"
