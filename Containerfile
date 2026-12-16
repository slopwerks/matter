FROM ubuntu:24.04

ARG ANDROID_NDK_VERSION=29.0.13113456
ARG FLUTTER_VERSION=3.50.1
ARG ANDROID_CMDLINE_TOOLS_VERSION=11076708
# The dev user's uid/gid must match the host user running `podman run --userns=keep-id`
ARG DEV_UID=1000
ARG DEV_GID=1000

ENV ANDROID_HOME=/opt/android-sdk \
    ANDROID_SDK_ROOT=/opt/android-sdk \
    ANDROID_NDK_VERSION=${ANDROID_NDK_VERSION} \
    ANDROID_NDK_HOME=/opt/android-sdk/ndk/${ANDROID_NDK_VERSION} \
    ANDROID_NDK_ROOT=/opt/android-sdk/ndk/${ANDROID_NDK_VERSION} \
    CARGO_HOME=/opt/cargo \
    RUSTUP_HOME=/opt/rustup \
    HOME=/home/dev \
    PATH=/opt/flutter/bin:/opt/flutter/bin/cache/dart-sdk/bin:/opt/android-sdk/cmdline-tools/latest/bin:/opt/android-sdk/platform-tools:/opt/cargo/bin:/opt/rustup/bin:${PATH}

RUN apt-get update \
    && apt-get install --no-install-recommends -y \
        clang \
        cmake \
        curl \
        git \
        lib32stdc++6 \
        lib32z1 \
        libglu1-mesa-dev \
        libgtk-3-dev \
        libsecret-1-dev \
        liblzma-dev \
        ninja-build \
        openjdk-17-jdk \
        pkg-config \
        unzip \
        xz-utils \
        zip \
    && rm -rf /var/lib/apt/lists/*

# Own every toolchain/cache location up front so all subsequent installs (and the
# runtime `--userns=keep-id` processes) can write. ubuntu:24.04 may already ship an
# account at uid/gid 1000 ("ubuntu"); reuse it instead of creating a duplicate —
# keep-id matches numerically, so the name is irrelevant. /home/dev always exists,
# owned by the dev uid, regardless of which account (if any) holds that uid.
RUN getent passwd "${DEV_UID}" >/dev/null 2>&1 \
        || useradd --uid "${DEV_UID}" --gid "${DEV_GID}" --create-home --shell /bin/bash dev; \
    install -d -o "${DEV_UID}" -g "${DEV_GID}" \
        /home/dev /opt/flutter /opt/android-sdk /opt/cargo /opt/rustup

USER "${DEV_UID}:${DEV_GID}"

RUN mkdir -p "${ANDROID_SDK_ROOT}/cmdline-tools" \
    && curl --fail --silent --show-error --location \
        "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_VERSION}_latest.zip" \
        --output /tmp/android-command-line-tools.zip \
    && unzip -q /tmp/android-command-line-tools.zip -d "${ANDROID_SDK_ROOT}/cmdline-tools" \
    && mv "${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools" "${ANDROID_SDK_ROOT}/cmdline-tools/latest" \
    && rm /tmp/android-command-line-tools.zip

RUN curl --fail --silent --show-error --location \
        "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
        --output /tmp/flutter.tar.xz \
    && tar -xJf /tmp/flutter.tar.xz -C /opt \
    && rm /tmp/flutter.tar.xz

RUN curl --proto '=https' --tlsv1.2 --fail --silent --show-error https://sh.rustup.rs \
        | sh -s -- -y --default-toolchain stable \
    && rustup target add aarch64-linux-android \
    && cargo install --locked cargo-ndk \
    && cargo install --locked flutter_rust_bridge_codegen --version 2.13.0 \
    && cargo install --locked cargo-expand --version 1.0.129

RUN yes | sdkmanager --licenses >/dev/null \
    && sdkmanager \
        "platform-tools" \
        "platforms;android-37.2" \
        "build-tools;35.0.0" \
        "ndk;${ANDROID_NDK_VERSION}" \
    && flutter precache --android \
    && flutter doctor

WORKDIR /workspace
ENTRYPOINT ["/bin/bash"]
