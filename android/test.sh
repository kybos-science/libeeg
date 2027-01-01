#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
: "${JAVA_HOME:?Set JAVA_HOME to JDK 17 or newer}"
jar=${ANDROID_JAR:-${ANDROID_HOME:?Set ANDROID_JAR or ANDROID_HOME}/platforms/android-35/android.jar}
out=.zig-cache/android-test
mkdir -p "$out"
case "$(uname -s)" in
  Darwin) os=darwin; lib=libeeg_android.dylib ;;
  Linux) os=linux; lib=libeeg_android.so ;;
  *) echo "Use macOS or Linux for host checks"; exit 1 ;;
esac
"$JAVA_HOME/bin/javac" --release 11 -Xlint:all -Werror -cp "$jar" -d "$out" android/src/science/kybos/libeeg/*.java android/Smoke.java
zig build -Doptimize=ReleaseFast
cc -std=c11 -Wall -Wextra -Werror -shared -fPIC -Iinclude -I"$JAVA_HOME/include" \
   -I"$JAVA_HOME/include/$os" android/bridge.c zig-out/lib/libeeg.a -lm -o "$out/$lib"
"$JAVA_HOME/bin/java" -ea -Xcheck:jni -Djava.library.path="$out" -cp "$out" science.kybos.libeeg.Smoke
zig build -Dtarget=aarch64-linux-android -Dcpu=baseline -Doptimize=ReleaseFast --prefix "$out/arm64-v8a"
if [ -n "${ANDROID_NDK_HOME:-}" ]; then
  cmake -S android -B "$out/build" -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-26 -DLIBEEG_ROOT="$PWD/$out"
  cmake --build "$out/build"
fi
