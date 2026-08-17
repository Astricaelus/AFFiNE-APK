# Android

AFFiNE Android app.

## v0.27.3 stable no-GMS build

This `v0.27.3-apk` branch deliberately removes Firebase, Crashlytics, Firebase
Storage, and the Google Services Gradle plugin. It does not remove AndroidX,
Material Components, or the `google()` Maven repository: those are Android
build dependencies, not Google Mobile Services bundled into the APK.

The removed `AuthInitializer` did not initialize login or session state. It
waited for the first WebView page load, uploaded previous-day log files to
Firebase Storage, and deleted a log after a successful upload. Authentication
continues through `AuthPlugin`; password, magic-link, OAuth, token refresh, and
logout do not depend on Firebase or Google Play Services. Release builds still
write logs under the app-private `files/logs/` directory, but this branch does
not upload or automatically delete old logs.

### Install tools manually

Do not use a `curl | bash` installer or a repository bootstrap script. Download
each tool from its vendor, verify its checksum/signature, then install it using
your normal system or user-level process.

1. **Node.js:** `fnm` is a good choice. Install `fnm` itself manually, then use
   it to install and select the exact Node version required by `.nvmrc`:

   ```bash
   fnm install 22.23.1
   fnm use 22.23.1
   node --version
   corepack enable
   yarn --version
   ```

   The repository already contains Yarn 4.13.0 in `.yarn/releases`; do not
   install a global Yarn. SDKMAN is suitable for managing the JDK, but it does
   not manage Android SDK packages.

2. **JDK:** use SDKMAN to select a verified JDK **21** distribution. Ensure
   `java`, `javac`, and `keytool` resolve from that active JDK and that
   `JAVA_HOME` names it.

3. **Android:** download the Android **Command-line Tools** ZIP manually. The
   official installation layout must be exactly this after extracting and
   moving the _contents_ of the ZIP's `cmdline-tools` directory into `latest`:

   ```text
   /absolute/path/to/Android/Sdk/
     cmdline-tools/
       latest/
         bin/sdkmanager
         lib/
         NOTICE.txt
         source.properties
   ```

   Android documents `ANDROID_HOME` as the SDK location; `ANDROID_SDK_ROOT` is
   deprecated. Use `sdkmanager`, not SDKMAN, to list and install Android SDK
   packages. First list stable packages, then accept licenses and install each
   required package explicitly:

   ```bash
   "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
     --sdk_root="$ANDROID_HOME" --list --channel=0
   "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
     --sdk_root="$ANDROID_HOME" --licenses
   "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
     --sdk_root="$ANDROID_HOME" --channel=0 "platform-tools"
   "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
     --sdk_root="$ANDROID_HOME" --channel=0 "platforms;android-36"
   "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
     --sdk_root="$ANDROID_HOME" --channel=0 "build-tools;35.0.0"
   "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
     --sdk_root="$ANDROID_HOME" --channel=0 "build-tools;36.0.0"
   "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
     --sdk_root="$ANDROID_HOME" --channel=0 "ndk;<one-stable-version-from-the-list>"
   ```

   `platforms;android-36` supplies the compile SDK. This project does not set
   `buildToolsVersion`, so Android Gradle Plugin 8.13.2 selects its default
   Build Tools 35.0.0 for the Gradle build. Build Tools 36.0.0 separately
   supplies the exact `aapt2`, `apksigner`, and `zipalign` binaries used by the
   release script. Install both revisions explicitly to prevent Gradle from
   downloading 35.0.0 during the first build and to satisfy the script's 36.0.0
   checks.

   This project selects the lexicographically latest installed NDK rather than
   pinning one. Install exactly one stable NDK version, then use that same
   version below. It compiles and targets SDK 36, has min SDK 24, and builds
   arm64 by default.

4. **Rust:** install Rust **1.96.0** and its Android arm64 target manually:

   ```bash
   rustup toolchain install 1.96.0
   rustup target add aarch64-linux-android --toolchain 1.96.0
   ```

5. **Host utilities:** the checked release script currently assumes Linux with
   a GNU userland. It requires Bash, Python 3, Git, `awk`, GNU `find`, GNU
   coreutils (including `readlink`, `sha256sum`, and `sort`), ripgrep (`rg`),
   and `unzip`. `curl` and `tar` may be useful while installing tools manually,
   but the release script does not invoke them. The first normal build will
   separately fetch the Gradle 8.14.3 distribution, Yarn packages, Maven
   artifacts, and Cargo crates; inspect each command and its output before
   running it.

### Configure the checkout

Set the environment variables to your manually installed locations:

```bash
export JAVA_HOME=/absolute/path/to/jdk-21
export ANDROID_HOME=/absolute/path/to/Android/Sdk
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/<the-one-version-you-installed>"
export ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
```

Create the ignored `packages/frontend/apps/android/App/local.properties` with
your own absolute paths:

```properties
sdk.dir=/absolute/path/to/Android/Sdk
rust.cargoCommand=/absolute/path/to/cargo
rust.rustcCommand=/absolute/path/to/rustc
```

### Build a stable debug APK

Run each command manually. `BUILD_TYPE=stable` is required: if omitted, this
tag defaults to canary. Canary is never used in this branch's build path.

```bash
yarn install --immutable --inline-builds
BUILD_TYPE=stable PUBLIC_PATH=/ AFFINE_VERSION=0.27.3 \
  yarn affine @affine/android build
AFFINE_VERSION=0.27.3 yarn workspace @affine/android cap sync
cd packages/frontend/apps/android/App
VERSION_NAME=0.27.3 ./gradlew :app:assembleStableDebug --no-daemon --stacktrace
```

The result is automatically debug-signed and installable:

```text
app/build/outputs/apk/stable/debug/app-stable-debug.apk
```

It cannot update an APK signed with a different key, including either the
official AFFiNE APK or the locally signed release described below. Installing
the debug APK first therefore requires uninstalling it before installing the
local release APK. A normal uninstall deletes the app's private data; sync or
export anything important before doing so.

### Self-signed stable arm64-v8a release APK

An installable release APK must be signed. Generate a private local keystore
once and keep its passwords out of the repository:

```bash
"$JAVA_HOME/bin/keytool" -genkeypair -v \
  -storetype PKCS12 \
  -keystore packages/frontend/apps/android/affine.keystore \
  -alias key0 -keyalg RSA -keysize 4096 -validity 3650
chmod 600 packages/frontend/apps/android/affine.keystore
```

Use the same password for the PKCS12 keystore and the `key0` entry, then enter
that password at both build-script prompts. The default keystore path is
Git-ignored, but that is not a substitute for secure storage: keep encrypted,
access-controlled backups of the keystore and its password. Every future local
APK that should update this installation must use this exact keystore and
alias. Losing the key requires an uninstall and fresh installation, which
normally deletes the app's private data.

Then run the checked build script from the checkout root:

```bash
./scripts/build-v0.27.3-stable-arm64-v8a-release-apk.sh
```

The script prompts for both signing passwords when they are not already set in
`AFFINE_ANDROID_KEYSTORE_PASSWORD` and
`AFFINE_ANDROID_KEYSTORE_ALIAS_PASSWORD`. It verifies all of the following:

- `HEAD` is the exact `v0.27.3` source commit;
- the Android build and runtime contain no Firebase, Crashlytics, Google
  Services, or Play Services references;
- the web bundle is production `stable`, identifies as `0.27.3`, and targets
  AFFiNE Cloud at `https://app.affine.pro`;
- Gradle assembles the `stableRelease` variant for arm64-v8a only;
- the final APK is aligned, signed, non-debuggable, and still contains the
  `affine://authentication` OAuth callback.

The final APK and checksum are written to:

```text
packages/frontend/apps/android/App/output/
  AFFiNE-v0.27.3-stable-arm64-v8a-no-gms-release.apk
  AFFiNE-v0.27.3-stable-arm64-v8a-no-gms-release.apk.sha256
```

There is no useful "unsigned but installable" Android APK: Android rejects
unsigned APKs. A locally signed APK also cannot update an official AFFiNE APK
or an APK signed by a different local key.

### Installation and data safety

The stable release keeps the official package ID `app.affine.pro`. It cannot be
installed alongside official AFFiNE, and Android will reject an in-place update
because the official and local signing certificates differ. Before uninstalling
an existing AFFiNE installation, confirm that Cloud workspaces are fully synced
and export any local-only workspace or unsynced changes. A normal uninstall
removes local databases, WebView data, settings, and encrypted login
credentials. Cloud-synced content can be downloaded again after signing in;
local-only or unsynced content cannot.

The app does not require Google Play Services for AFFiNE Cloud authentication.
Password and magic-link sign-in use HTTPS, while Google and Apple OAuth use a
browser flow returning through `affine://authentication`. A no-GMS phone still
needs a working Android System WebView, a browser, and network access to the
selected OAuth provider.
