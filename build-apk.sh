#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

PROJECT_DIR=""
APP_NAME="ARTEX"
PKG_NAME="com.artemforand.artex"
OUT_APK=""
ABI="arm64-v8a"
SKIP_RUST=0

while [ $# -gt 0 ]; do
  case "$1" in
    --project) PROJECT_DIR="$2"; shift 2 ;;
    --name)    APP_NAME="$2"; shift 2 ;;
    --pkg)     PKG_NAME="$2"; shift 2 ;;
    --out)     OUT_APK="$2"; shift 2 ;;
    --abi)     ABI="$2"; shift 2 ;;
    --skip-rust) SKIP_RUST=1; shift ;;
    -h|--help)
      echo "Использование: $0 [--project <папка>] [--name <имя>] [--pkg <пакет>] [--out <файл.apk>] [--abi arm64-v8a|armeabi-v7a]"
      exit 0 ;;
    *) echo "Неизвестный параметр: $1"; exit 1 ;;
  esac
done

[ -n "$OUT_APK" ] || OUT_APK="${APP_NAME}.apk"

IS_TERMUX=0
if [ -n "${PREFIX:-}" ] && [ -d "/data/data/com.termux" ]; then
  IS_TERMUX=1
fi

if [ "$IS_TERMUX" -eq 1 ]; then
  if ! command -v aapt >/dev/null 2>&1 || ! command -v apksigner >/dev/null 2>&1; then
    pkg install -y rust clang aapt apksigner d8 openjdk-17 zip >/dev/null
  fi
fi

# Поиск Android SDK (если не Termux)
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
if [ "$IS_TERMUX" -eq 0 ] && [ -z "$SDK" ]; then
  for cand in "$HOME/Android/Sdk" "$HOME/Library/Android/sdk" "/opt/android-sdk" "/usr/local/lib/android/sdk"; do
    if [ -d "$cand" ]; then SDK="$cand"; break; fi
  done
fi

find_tool() {
  local name="$1"
  if command -v "$name" >/dev/null 2>&1; then
    command -v "$name"; return 0
  fi
  if [ -n "$SDK" ] && [ -d "$SDK/build-tools" ]; then
    local found
    found=$(find "$SDK/build-tools" -maxdepth 2 -name "$name" 2>/dev/null | sort -V | tail -n 1 || true)
    if [ -n "$found" ]; then echo "$found"; return 0; fi
  fi
  return 1
}

AAPT=$(find_tool aapt || true)
D8=$(find_tool d8 || true)
APKSIGNER=$(find_tool apksigner || true)
ZIPALIGN=$(find_tool zipalign || true)

if [ -z "$AAPT" ] || [ -z "$D8" ] || [ -z "$APKSIGNER" ]; then
  echo "Ошибка: нужны aapt, d8 и apksigner (установите Android SDK build-tools или запустите в Termux)."
  exit 1
fi

if [ -z "${ANDROID_JAR:-}" ]; then
  if [ "$IS_TERMUX" -eq 1 ] && [ -f "$PREFIX/share/aapt/android.jar" ]; then
    ANDROID_JAR="$PREFIX/share/aapt/android.jar"
  elif [ -n "$SDK" ] && [ -d "$SDK/platforms" ]; then
    ANDROID_JAR=$(find "$SDK/platforms" -maxdepth 2 -name "android.jar" 2>/dev/null | sort -V | tail -n 1 || true)
  fi
fi

if [ -z "${ANDROID_JAR:-}" ] || [ ! -f "$ANDROID_JAR" ]; then
  echo "Ошибка: не найден android.jar (задайте ANDROID_JAR или ANDROID_SDK_ROOT)."
  exit 1
fi

# Сборка Rust-библиотеки (.so)
LIB_PATH=""
if [ "$SKIP_RUST" -eq 0 ]; then
  if [ "$IS_TERMUX" -eq 1 ]; then
    cargo build --release --lib
    LIB_PATH="target/release/libpocketnodes.so"
  else
    case "$ABI" in
      arm64-v8a)   RUST_TARGET="aarch64-linux-android" ;;
      armeabi-v7a) RUST_TARGET="armv7-linux-androideabi" ;;
      x86_64)      RUST_TARGET="x86_64-linux-android" ;;
      *) echo "Неподдерживаемый ABI: $ABI"; exit 1 ;;
    esac
    if command -v cargo-ndk >/dev/null 2>&1; then
      cargo ndk -t "$ABI" build --release --lib
      LIB_PATH="target/$RUST_TARGET/release/libpocketnodes.so"
    else
      rustup target add "$RUST_TARGET" >/dev/null 2>&1 || true
      cargo build --release --lib --target "$RUST_TARGET"
      LIB_PATH="target/$RUST_TARGET/release/libpocketnodes.so"
    fi
  fi
else
  LIB_PATH=$(find target -name "libpocketnodes.so" | head -n 1 || true)
fi

if [ -z "$LIB_PATH" ] || [ ! -f "$LIB_PATH" ]; then
  echo "Ошибка: не найден libpocketnodes.so"
  exit 1
fi

rm -rf build
mkdir -p build/gen build/classes build/apk/lib/"$ABI" build/assets

cp "$LIB_PATH" build/apk/lib/"$ABI"/

# Подготовка AndroidManifest.xml (поддержка кастомного имени/пакета для standalone APK)
cp android/AndroidManifest.xml build/AndroidManifest.xml
if [ "$PKG_NAME" != "com.artemforand.artex" ] || [ "$APP_NAME" != "ARTEX" ]; then
  python3 - "$PKG_NAME" "$APP_NAME" << 'PYEOF'
import sys
pkg, name = sys.argv[1], sys.argv[2]
with open("build/AndroidManifest.xml", "r", encoding="utf-8") as f:
    xml = f.read()
xml = xml.replace('package="com.artemforand.artex"', f'package="{pkg}"')
xml = xml.replace('android:label="ARTEX"', f'android:label="{name}"')
with open("build/AndroidManifest.xml", "w", encoding="utf-8") as f:
    f.write(xml)
PYEOF
fi

# Если указан проект — упаковываем его в assets/project
AAPT_ASSETS=""
if [ -n "$PROJECT_DIR" ]; then
  if [ ! -f "$PROJECT_DIR/project.lua" ]; then
    echo "Ошибка: в '$PROJECT_DIR' нет project.lua"
    exit 1
  fi
  mkdir -p build/assets/project
  cp -R "$PROJECT_DIR"/. build/assets/project/
  touch build/assets/project/.standalone
  AAPT_ASSETS="-A build/assets"
fi

AAPT_RES=""
[ -d android/res ] && AAPT_RES="-S android/res"

# Своя иконка проекта (app_icon в project.lua) вместо стандартной
if [ -n "${PROJECT_DIR:-}" ] && [ -d android/res ]; then
  ICON=$(sed -n 's/^[[:space:]]*app_icon[[:space:]]*=[[:space:]]*"\(.*\)",.*/\1/p' "$PROJECT_DIR/project.lua" 2>/dev/null | head -n1)
  ICON="${ICON#res/}"
  if [ -n "$ICON" ] && [ -f "$PROJECT_DIR/$ICON" ] && [[ "$ICON" == *.png ]]; then
    rm -rf build/res && cp -R android/res build/res
    for f in build/res/mipmap-*/ic_launcher.png; do cp "$PROJECT_DIR/$ICON" "$f"; done
    AAPT_RES="-S build/res"
  fi
fi
"$AAPT" package -f -m -J build/gen -M build/AndroidManifest.xml -I "$ANDROID_JAR" $AAPT_RES $AAPT_ASSETS -F build/base.apk
javac -source 8 -target 8 -cp "$ANDROID_JAR" -d build/classes android/*.java
CLASS_FILES=$(find build/classes -name '*.class')
"$D8" --lib "$ANDROID_JAR" --output build/apk $CLASS_FILES

(cd build/apk && zip -qr ../base.apk .)

ALIGNED_APK="build/aligned.apk"
if [ -n "$ZIPALIGN" ]; then
  "$ZIPALIGN" -f -p 4 build/base.apk "$ALIGNED_APK"
else
  cp build/base.apk "$ALIGNED_APK"
fi

[ -f debug.keystore ] || keytool -genkey -keystore debug.keystore -storepass android -alias k -keypass android -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=artex"
"$APKSIGNER" sign --ks debug.keystore --ks-pass pass:android --out "$OUT_APK" "$ALIGNED_APK"

echo "Готово: $OUT_APK"
