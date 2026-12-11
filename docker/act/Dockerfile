# syntax=docker/dockerfile:1.7
#
# Container image for running .github/workflows/avd.yml locally with `act`.
#
# Why a custom image instead of catthehacker/ubuntu:act-latest:
#   * Kleaf/bazel needs a JDK, python3-venv, bsdmainutils(hexdump), dtc, rsync,
#     cpio, kmod, zstd/lz4/xz and the libncurses/libtinfo shims for prebuilt clang.
#   * We pre-slim at build time, which is what endersonmenezes/free-disk-space
#     does at runtime on GitHub. On a controlled image that step is pointless
#     (and its `apt-get purge` of package globs that do not exist can exit 100).
#   * `node` MUST be present: act runs JS actions (actions/checkout,
#     upload-artifact, softprops/action-gh-release) by shelling out to `node`.
#
# Build:  docker build -f docker/act/Dockerfile -t gki-act:local docker/act
# Host requirement: >= 150 GB free on the docker data root, >= 16 GB RAM.

ARG UBUNTU_VERSION=22.04
FROM ubuntu:${UBUNTU_VERSION}

SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG DEBIAN_FRONTEND=noninteractive
ARG NODE_MAJOR=20

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TZ=UTC \
    GIT_TERMINAL_PROMPT=0 \
    GIT_LFS_SKIP_SMUDGE=1 \
    REPO_URL=https://android.googlesource.com/tools/repo

# ---------------------------------------------------------------------------
# 1. Kernel / Kleaf build toolchain
#    Deliberately mirrors what `repo sync` does NOT bring down itself.
# ---------------------------------------------------------------------------
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl wget gnupg openssh-client \
        git git-lfs \
        build-essential binutils \
        bc bison flex \
        libssl-dev libelf-dev libncurses-dev libncurses5 libtinfo5 \
        libsqlite3-0 libxml2 \
        cpio kmod rsync file \
        zip unzip xz-utils zstd lz4 \
        patch diffstat quilt \
        perl python3 python3-pip python3-venv python-is-python3 \
        bsdmainutils device-tree-compiler \
        jq sudo lsb-release locales \
        openjdk-17-jdk-headless \
    && locale-gen C.UTF-8 \
    && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# 2. `repo` — the AOSP manifest tool. avd.yml re-downloads it into the
#    workspace at runtime; installed here too so the image is usable by hand.
# ---------------------------------------------------------------------------
RUN curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo \
        -o /usr/local/bin/repo \
    && chmod 0755 /usr/local/bin/repo \
    && repo --version

# ---------------------------------------------------------------------------
# 3. `gh` — needed by avd.yml's tag-generation step:
#      LATEST_TAG=$(gh api repos/${{ github.repository }}/tags --jq '.[0].name')
# ---------------------------------------------------------------------------
RUN install -d -m 0755 /etc/apt/keyrings \
    && wget -qO- https://cli.github.com/packages/githubcli-archive-keyring.gpg \
         > /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
         > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# 4. Node.js — REQUIRED by act to execute JS-based actions.
# ---------------------------------------------------------------------------
RUN curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/* \
    && node --version

# ---------------------------------------------------------------------------
# 5. Git identity + safe.directory.
#    act bind-mounts the host checkout, so container root hits "dubious
#    ownership" without safe.directory. clean-kernel-flags also runs
#    `git commit`, so identity must exist before the workflow sets it.
#    postBuffer avoids RPC 500s on large `repo sync` pushes.
# ---------------------------------------------------------------------------
RUN git config --system --add safe.directory '*' \
    && git config --system user.name  "act-bot" \
    && git config --system user.email "act-bot@localhost" \
    && git config --system http.postBuffer 524288000 \
    && git config --system core.compression 0 \
    && git config --system http.lowSpeedLimit 1000 \
    && git config --system http.lowSpeedTime 60

# ---------------------------------------------------------------------------
# 6. Sanity check: fail the build early if act's prerequisites are missing.
# ---------------------------------------------------------------------------
RUN set -eux; \
    for t in bash git node jq curl wget zip unzip patch perl python3 \
             repo gh java file cpio rsync zstd lz4; do \
        command -v "$t" >/dev/null || { echo "MISSING: $t"; exit 1; }; \
    done; \
    echo "act prerequisites OK"

WORKDIR /workspace
ENV PATH="/usr/local/bin:${PATH}"

LABEL org.opencontainers.image.title="gki-act" \
      org.opencontainers.image.description="act runner image for GKI_KernelSU_SUSFS avd.yml"
