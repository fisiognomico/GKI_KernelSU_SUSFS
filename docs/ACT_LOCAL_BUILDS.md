# Running the AVD workflow locally with `act`

Validate the **current** `.github/workflows/avd.yml` before any GitLab rewrite.
This is the cheapest way to prove the two AVD targets actually build, and it
gives you a known-good baseline to diff the GitLab port against.

Files added:

```
docker/act/Dockerfile     runner image (ubuntu 22.04 + Kleaf toolchain + node + gh)
docker/act/.dockerignore
.actrc                    act defaults, so `act` works with no flags
scripts/act-release.sh    image / build / release orchestration
```

---

## Prerequisites

```bash
brew install act          # or your package manager
# Docker Desktop (or colima) must be running:
docker info
```

Host requirements — these are not optional:

| Resource | Needed | Why |
|---|---|---|
| Disk | **≥ 60 GB free** for `JOBS=1`, ≥ 110 GB for `JOBS=2` | each job does its own `repo sync` (~6–10 GB) + bazel `out/` (~20–40 GB) |
| RAM | ≥ 16 GB | `--concurrent-jobs 1` → one bazel+clang build at a time |
| CPU | ≥ 4 cores | `repo sync -j$(nproc)` and bazel both scale with cores |

`act` gives every job a **fresh container** and destroys it afterwards, so disk
is reclaimed between jobs — but the peak is per-job, not cumulative, only if
`--concurrent-jobs 1`.

---

## Usage

```bash
./scripts/act-release.sh image     # build gki-act:local (~5 min, needs network)

# 1. Validate the builds only — no release side effects, release_type=Actions
./scripts/act-release.sh build

# 2. One target at a time (much easier to debug)
./scripts/act-release.sh build -j build-avd
./scripts/act-release.sh build -j build-avd-android16

# 3. Both builds + a real GitHub release
FORCE_RELEASE=1 GITHUB_TOKEN=ghp_xxx ./scripts/act-release.sh release
```

Useful extras:

```bash
act --list -W .act/avd.act.yml           # jobs in the overlay
./scripts/act-release.sh build --dryrun  # print the plan, run nothing
./scripts/act-release.sh build -v        # verbose
KSU_COMMIT=<sha> ./scripts/act-release.sh build
```

Artifacts land in `.act/artifacts/` (git-ignored).

---

## The one workflow change (and why it's an overlay, not an edit)

`avd.yml` is already act-compatible: no `matrix`, no `concurrency`, no
reusable-workflow indirection. The single blocker is
`endersonmenezes/free-disk-space@v3`, which runs

```
apt-get purge -y azure-cli google-cloud-cli microsoft-edge-stable \
  google-chrome-stable firefox postgresql* temurin-* *llvm* mysql* dotnet-sdk-*
```

Most of those package globs match nothing in an Ubuntu base image, so `apt-get`
exits **100** and the step fails the job. And on a purpose-built image the step
is pointless anyway — slimming is what `docker build` already did.

Rather than mutate the real workflow, `scripts/act-release.sh` **generates an
overlay** at `.act/avd.act.yml` with exactly three tokens changed
(`if: true` → `if: false` on those three steps) and then asserts the result:

- `if: true` count must be `0`
- `free-disk-space` occurrence count must still be `3`

Verified diff — nothing else changes:

```
74c74   if: true  ->  if: false
280c280 if: true  ->  if: false
483c483 if: true  ->  if: false
```

So `avd.yml` stays the single source of truth for the GitLab port, and if the
workflow drifts the overlay generation fails loudly instead of silently
producing a stale copy.

---

## What `act` does *not* emulate faithfully

| Behaviour | Status | Workaround |
|---|---|---|
| `permissions:` block | ignored | n/a locally |
| `actions/*-artifact@v4` | works on recent act via `--artifact-server-path`; **v4 support has been version-dependent** — check `act --version` | see fallback below |
| `softprops/action-gh-release` | runs for real against `api.github.com` | use `build` mode, or a scratch fork |
| `gh api repos/${{ github.repository }}/tags` | talks to the **real** repo → derives a real next tag | same |
| `$GITHUB_ENV` / `$GITHUB_OUTPUT` / `$GITHUB_PATH` | supported | — |
| `timeout-minutes` | honoured in recent act | — |
| `endersonmenezes/free-disk-space` | fails | overlay disables it |
| `ubuntu-latest` identity | ubuntu 22.04, not 24.04 | intentional; AOSP 6.1/6.12 trees are best-tested on 22.04 |

### Artifact fallback (if `upload-artifact@v4` misbehaves under act)

Bind-mount a host directory shared by all job containers and copy around act's
artifact server. In the overlay:

```yaml
# appended to each build-avd* job
    - name: ACT artifacts out
      if: ${{ env.ACT }}
      run: |
        mkdir -p /act-artifacts/$GITHUB_JOB
        cp -r "$GITHUB_WORKSPACE/avd-artifacts/." /act-artifacts/$GITHUB_JOB/
```

and run with `--container-options "--shm-size=4g --volume $PWD/.act/shared:/act-artifacts"`.
Then the release job reads `.act/shared/build-avd/` and
`.act/shared/build-avd-android16/` instead of `actions/download-artifact`.
`act` sets `ACT=true` in every container, so the step is a no-op on GitHub.

---

## Release safety warning

`avd.yml`'s `release` job does `needs: [build-avd, build-avd-android16]` and then
**really** creates a tag (`vX.Y.Z-r1`) and a GitHub Release in
`${{ github.repository }}`, which `act` resolves from your git remote. In this
checkout that is `fisiognomico/GKI_KernelSU_SUSFS`.

So `release` is gated behind `FORCE_RELEASE=1` in the script. Recommended flow:

1. `./scripts/act-release.sh build -j build-avd` — iterate until green.
2. Same for `build-avd-android16`.
3. Only then `FORCE_RELEASE=1 GITHUB_TOKEN=… ./scripts/act-release.sh release`.

If you want releases without touching production, point `origin` at a scratch
fork for the release run.

---

## Expected wall clock

| Phase | Time |
|---|---|
| `image` (first build) | ~5 min |
| `repo sync` per target | 5–12 min |
| patch application per target | 1–3 min |
| `tools/bazel build --config=fast --lto=thin` | 25–50 min |
| **per target end-to-end** | **~40–65 min** |
| both targets, `JOBS=1` | ~1.5–2 h |
| both targets, `JOBS=2` | ~1–1.2 h |

The `timeout-minutes: 60` in `avd.yml` is tight on a 4-core host — another
reason to prefer `JOBS=1` and a machine with 8+ cores.

---

## Debugging without burning 50-minute cycles

The steps are plain bash, so run them directly in the image instead of through
act. This is the single biggest time-saver:

```bash
docker run --rm -it --shm-size=4g \
  -v "$PWD:/workspace" -w /workspace \
  -e GITHUB_WORKSPACE=/workspace \
  gki-act:local bash
```

Then reproduce by hand:

```bash
mkdir -p kernel && cd kernel
repo init -u https://android.googlesource.com/kernel/manifest \
          -b common-android14-6.1-2025-12 --depth=1
repo sync -c -j$(nproc) --fail-fast --no-tags --force-sync --no-clone-bundle
```

…and iterate on the patch/build steps in-place. Only go back to `act` once a
step is known-good.
