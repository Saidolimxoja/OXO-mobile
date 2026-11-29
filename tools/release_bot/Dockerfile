# Build context is the repo root:
#   docker build -f tools/release_bot/Dockerfile .

# cirruslabs publishes images with a delay: the newest tag (3.44.0) is older than the
# Flutter that CI and the app use, so the image is only a carrier of the Android SDK
# and the Flutter git checkout, and Flutter is switched to FLUTTER_VERSION below.
ARG BASE_FLUTTER_TAG=3.44.0
FROM ghcr.io/cirruslabs/flutter:${BASE_FLUTTER_TAG}

# Same version as .github/workflows/ci.yml
ARG FLUTTER_VERSION=3.47.7

# Runs as root: Flutter/Android SDK live in root-owned dirs of the base image and the
# build writes to them (licenses, platform downloads), and /data is a bind mount whose
# owner is chosen by the server, so a fixed non-root uid would break it.
ENV FLUTTER_SUPPRESS_ANALYTICS=true \
    CI=true

# Only the one tag, shallow: the base image's Flutter clone is shallow, and
# `fetch --tags` pulls the whole history (over a million objects)
RUN git config --global --add safe.directory '*' \
    && git -C "$FLUTTER_ROOT" fetch --depth 1 origin "refs/tags/$FLUTTER_VERSION:refs/tags/$FLUTTER_VERSION" \
    && git -C "$FLUTTER_ROOT" checkout --force "$FLUTTER_VERSION" \
    && flutter config --no-analytics \
    && flutter --version \
    && flutter precache --android

# Licenses are normally accepted in the base image; this is a no-op safety net.
RUN yes | flutter doctor --android-licenses > /dev/null || true

# SDK packages the prod build asks for. Without them Gradle downloads ~2 GB into the
# container layer on the first build after every redeploy. NDK = `flutter.ndkVersion` of
# FLUTTER_VERSION, platform = a plugin's compileSdk (the app's own one ships with the base
# image), CMake = the Flutter Gradle plugin's default. A mismatch after an upgrade is not fatal: Gradle fetches the rest.
ARG ANDROID_NDK_VERSION=28.2.13676358
ARG ANDROID_EXTRA_PLATFORM=android-35
ARG ANDROID_CMAKE_VERSION=3.22.1
RUN yes | sdkmanager --install \
        "ndk;$ANDROID_NDK_VERSION" \
        "platforms;$ANDROID_EXTRA_PLATFORM" \
        "cmake;$ANDROID_CMAKE_VERSION" > /dev/null

WORKDIR /app
COPY tools/release_bot/pubspec.yaml tools/release_bot/pubspec.lock ./
RUN dart pub get

COPY tools/release_bot/analysis_options.yaml ./
COPY tools/release_bot/bin ./bin
COPY tools/release_bot/lib ./lib
RUN dart pub get --offline && dart compile exe bin/release_bot.dart -o /usr/local/bin/release_bot

WORKDIR /data
CMD ["release_bot"]
