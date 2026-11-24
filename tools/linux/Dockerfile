FROM ubuntu:22.04
ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
	ca-certificates curl git file xz-utils build-essential clang lld cmake ninja-build pkg-config \
	libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxi-dev libxss-dev libxfixes-dev \
	libxtst-dev libxkbcommon-dev libwayland-dev wayland-protocols libegl-dev libdecor-0-dev \
	libdbus-1-dev libudev-dev libibus-1.0-dev libcurl4-openssl-dev zlib1g-dev \
	xvfb x11-apps imagemagick xdotool mesa-vulkan-drivers libvulkan1 vulkan-tools \
	&& rm -rf /var/lib/apt/lists/*

ARG SDL=3.4.20
RUN curl -fsSL https://github.com/libsdl-org/SDL/releases/download/release-$SDL/SDL3-$SDL.tar.gz | tar -xz -C /tmp \
	&& cmake -S /tmp/SDL3-$SDL -B /tmp/sdl -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr/local \
		-DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF -DSDL_STATIC=OFF \
	&& cmake --build /tmp/sdl && cmake --install /tmp/sdl && ldconfig && rm -rf /tmp/sdl /tmp/SDL3-$SDL

ARG ODIN=dev-2026-11a
RUN mkdir -p /opt/odin && curl -fsSL https://github.com/odin-lang/Odin/releases/download/$ODIN/odin-linux-$TARGETARCH-$ODIN.tar.gz \
	| tar -xz -C /opt/odin --strip-components=1 \
	&& cd /opt/odin/vendor/stb/src && sh build_stb.sh
ENV PATH=/opt/odin:/root/.cargo/bin:$PATH

RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none \
	&& rustup toolchain install 1.99.1 --profile minimal --component rustfmt

RUN arch=$([ "$TARGETARCH" = arm64 ] && echo aarch64 || echo x86_64) \
	&& curl -fsSL -o /usr/local/bin/linuxdeploy https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous/linuxdeploy-$arch.AppImage \
	&& chmod +x /usr/local/bin/linuxdeploy
ENV APPIMAGE_EXTRACT_AND_RUN=1
RUN apt-get update && apt-get install -y --no-install-recommends librsvg2-bin && rm -rf /var/lib/apt/lists/*

ARG NU=0.116.1
RUN arch=$([ "$TARGETARCH" = arm64 ] && echo aarch64 || echo x86_64) \
	&& curl -fsSL https://github.com/nushell/nushell/releases/download/$NU/nu-$NU-$arch-unknown-linux-gnu.tar.gz \
	| tar -xz -C /usr/local/bin --strip-components=1 nu-$NU-$arch-unknown-linux-gnu/nu
WORKDIR /src
