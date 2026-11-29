# syntax=docker/dockerfile:1
# OrangeFox 14.1 (AOSP 14) build env for PD2415.
# The source tree lives in a Docker named volume (native ext4 inside the VM),
# NEVER bind-mounted from the case-insensitive macOS host.
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 LC_ALL=C.UTF-8 TZ=Etc/UTC

RUN apt-get update && apt-get install -y --no-install-recommends \
      bc bison build-essential ccache cpio curl device-tree-compiler flex g++-multilib \
      gcc-multilib git git-lfs gnupg gperf imagemagick \
      lib32ncurses-dev lib32readline-dev lib32z1-dev libelf-dev \
      liblz4-tool libncurses-dev libsdl1.2-dev libssl-dev libxml2 \
      libxml2-utils lz4 openjdk-17-jdk-headless \
      openssh-client \
      pngcrush python-is-python3 python3 ripgrep rsync schedtool squashfs-tools \
      unzip xsltproc zip zlib1g-dev \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL --retry 5 --retry-all-errors \
      https://storage.googleapis.com/git-repo-downloads/repo -o /usr/local/bin/repo \
    && chmod a+x /usr/local/bin/repo

RUN git lfs install --system \
    && git config --system http.version HTTP/1.1 \
    && git config --system http.postBuffer 524288000 \
    && git config --system core.compression 0 \
    && git config --system safe.directory '*'

# Non-root build user. GID 20 = macOS 'staff', so named-volume ownership matches.
ARG BUILD_USER=build
ARG BUILD_UID=1000
ARG BUILD_GID=20
RUN useradd -m -N -u "${BUILD_UID}" -g "${BUILD_GID}" -s /bin/bash "${BUILD_USER}"

# When Docker mounts an empty named volume it seeds it from the image path,
# so these directories must already be owned by the build user. No sudo is
# needed: named volumes replace the old --privileged loop-mount approach.
RUN mkdir -p /fox/out /ccache \
    && chown -R "${BUILD_UID}:${BUILD_GID}" /fox /ccache

ENV CCACHE_DIR=/ccache USE_CCACHE=1
WORKDIR /fox
USER build
CMD ["/bin/bash"]
