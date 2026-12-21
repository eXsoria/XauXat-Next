#!/usr/bin/env bash
set -euo pipefail
export PATH="$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
echo "Android toolchain"
kotlinc -version
ndk=$(ls -d "$ANDROID_HOME"/ndk/* | sort -V | tail -1)
build=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/x86_64-linux-android28-clang"
cargo +1.100.1 build --release --frozen -p xauxat-api --target x86_64-linux-android
kotlinc lab/mobile/Probe.kt -include-runtime -d "$RUNNER_TEMP/probe.jar"
"$build/d8" --min-api 28 --output "$RUNNER_TEMP" "$RUNNER_TEMP/probe.jar"
img="system-images;android-34;default;x86_64"
sdkmanager "emulator" "$img" >/dev/null
emulator -accel-check
export ANDROID_USER_HOME="$RUNNER_TEMP/next-android"
export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
avdmanager create avd --name nextm0 --package "$img" --device pixel_6 --path "$ANDROID_AVD_HOME/nextm0.avd" --force </dev/null
test -s "$ANDROID_AVD_HOME/nextm0.avd/config.ini"
if [[ ! -s "$ANDROID_AVD_HOME/nextm0.ini" ]]; then
  printf 'avd.ini.encoding=UTF-8\npath=%s\ntarget=android-34\n' "$ANDROID_AVD_HOME/nextm0.avd" >"$ANDROID_AVD_HOME/nextm0.ini"
fi
emulator -list-avds | grep -Fx nextm0
adb start-server
emulator -avd nextm0 -no-audio -no-window -no-snapshot -no-boot-anim -gpu software -no-metrics -no-skin -memory 2048 >"$RUNNER_TEMP/emulator.log" 2>&1 &
emu=$!
trap 'kill "$emu" 2>/dev/null || true' EXIT
for _ in {1..60}; do
  if ! kill -0 "$emu" 2>/dev/null; then tail -60 "$RUNNER_TEMP/emulator.log"; exit 1; fi
  if adb devices | grep -q '^emulator-'; then break; fi
  sleep 1
done
timeout 160 adb wait-for-device
timeout 180 bash -c 'until adb shell getprop sys.boot_completed | grep -q 1; do sleep 2; done'
adb push "$RUNNER_TEMP/classes.dex" target/x86_64-linux-android/release/libxauxat_api.so /data/local/tmp/
adb shell 'cd /data/local/tmp && chmod 444 classes.dex && CLASSPATH=/data/local/tmp/classes.dex app_process /system/bin lab.nextm0.ProbeKt /data/local/tmp/libxauxat_api.so' | grep -Fx kotlin-session-ok
