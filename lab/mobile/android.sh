#!/usr/bin/env bash
set -euo pipefail
export PATH="$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
echo "Android toolchain"
kotlinc -version
ndk=$(ls -d "$ANDROID_HOME"/ndk/* | sort -V | tail -1)
build=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/x86_64-linux-android28-clang"
cargo +1.100.1 build --release --frozen -p xauxat-api --target x86_64-linux-android
img="system-images;android-34;default;x86_64"
sdkmanager "emulator" "$img" "platforms;android-34" >/dev/null
android="$ANDROID_HOME/platforms/android-34/android.jar"
kotlinc lab/mobile/Probe.kt lab/mobile/ui/ProbeActivity.kt -classpath "$android" -include-runtime -d "$RUNNER_TEMP/probe.jar"
"$build/d8" --min-api 28 --lib "$android" --output "$RUNNER_TEMP" "$RUNNER_TEMP/probe.jar"
"$build/aapt2" link -I "$android" --manifest lab/mobile/ui/AndroidManifest.xml -o "$RUNNER_TEMP/unsigned.apk"
mkdir -p "$RUNNER_TEMP/lib/x86_64"
cp target/x86_64-linux-android/release/libxauxat_api.so "$RUNNER_TEMP/lib/x86_64/"
(cd "$RUNNER_TEMP" && zip -q -0 unsigned.apk classes.dex lib/x86_64/libxauxat_api.so)
"$build/zipalign" -f -p 4 "$RUNNER_TEMP/unsigned.apk" "$RUNNER_TEMP/aligned.apk"
# Disposable emulator key. The lab has no access to the release configuration.
export PROBE_PASS
PROBE_PASS="$(openssl rand -hex 16)"
keytool -genkeypair -keystore "$RUNNER_TEMP/probe.p12" -storepass:env PROBE_PASS -keypass:env PROBE_PASS \
  -alias fixture -keyalg RSA -keysize 2048 -validity 2 -dname 'CN=Local Emulator Fixture'
"$build/apksigner" sign --ks "$RUNNER_TEMP/probe.p12" --ks-pass env:PROBE_PASS \
  --out "$RUNNER_TEMP/ui.apk" "$RUNNER_TEMP/aligned.apk"
unset PROBE_PASS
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
adb install "$RUNNER_TEMP/ui.apk"
adb shell input keyevent KEYCODE_WAKEUP
adb shell wm dismiss-keyguard
wait_state() {
  local state expected
  for _ in {1..45}; do
    state=$(adb exec-out run-as lab.nextm0 cat files/state 2>/dev/null || true)
    for expected in "$@"; do
      if [[ "$state" == "$expected" ]]; then
        echo "Session UI reached $expected"
        return 0
      fi
    done
    sleep 1
  done
  case "$state" in
    ready|paused|resumed|recreated) ;;
    *) state=unavailable ;;
  esac
  echo "Session UI did not reach $* (last state $state)" >&2
  return 1
}
adb shell am start -W -n lab.nextm0/.ProbeActivity
wait_state ready
adb shell input keyevent KEYCODE_HOME
wait_state paused
adb shell am start -W -n lab.nextm0/.ProbeActivity
# HOME can leave the task stopped or cause an Activity relaunch.
wait_state resumed recreated
adb shell input keyevent KEYCODE_HOME
wait_state paused
# FLAG_ACTIVITY_NEW_TASK | FLAG_ACTIVITY_CLEAR_TASK. Require a different
# instance, still in the process that closed and rejected the old handle.
adb shell am start -W -f 0x10008000 -n lab.nextm0/.ProbeActivity
wait_state recreated
echo "kotlin-session-ui-ok"
