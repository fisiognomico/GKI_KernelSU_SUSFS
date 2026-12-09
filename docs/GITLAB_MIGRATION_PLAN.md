# GitHub Actions → GitLab CI migration plan

Scope: this repository (`fisiognomico/GKI_KernelSU_SUSFS`), AVD kernel builds.

---

## 1. Confirmed active targets

The AVD pipeline (`/.github/workflows/avd.yml`) has exactly **two** build jobs, and
`.github/kernel-config/avd.json` lists one of them:

| # | Target | Kernel | Android | Branch used by `download-kernel` |
|---|--------|--------|---------|----------------------------------|
| 1 | `AVD-6.1.157-android14-2025-12` | 6.1.157 | android14 | `common-android14-6.1-2025-12` |
| 2 | `AVD-6.12.38-android16-5` | 6.12.38 | android16 | `common-android16-6.12-5` ⚠ verify |

Everything else (5.10/5.15/6.6, AnyKernel3 output, BBG, `vTomsonek`/`Hakan`/
`MarionKernel`/`Neyugn` variants) lives in `main.yml` → `prepare.yml` → `build.yml`,
which the AVD pipeline **does not** call. That is the trimmable 60%.

---

## 2. Inventory: what actually has to be ported

### In scope (AVD path) — 1,111 lines of YAML

| File | Lines | Notes |
|---|---|---|
| `workflows/avd.yml` | 580 | 2 build jobs (near-identical, copy-pasted) + release job |
| `actions/fetch-commits` | 96 | `git ls-remote` for KSU / AnyKernel3 / patches / SUSFS branch→commit map |
| `actions/download-kernel` | 47 | `repo init` + `repo sync`, deprecated-branch rewrite |
| `actions/wksu` | 41 | `curl \| bash` setup.sh, `CONFIG_KSU`, version extraction |
| `actions/susfs` | 87 | clone susfs4ksu, config fragment, base patch `\|\| true` |
| `actions/susfs-patches` | 126 | 6 version-gated branches; **no `android16`/`6.12` case exists** |
| `actions/configure-kernel` | 56 | fragment append (BBR/IPSet/TTL) |
| `actions/apply-kernel-branding` | 49 | whole script is `if: false` → **dead code** |
| `actions/clean-kernel-flags` | 29 | `-dirty` strip, ABI exports removal, `git commit` |

### Out of scope once trimmed — 1,710 lines

`main.yml` (475) + `prepare.yml` (78) + `build.yml` (438) +
`apply-device-patches`/`bbg`/`hakan`/`telegram-notify`/`vtomsonek` (301) +
11 `kernel-config/*.json` (307) + issue templates.

---

## 3. GitHub primitive → GitLab primitive mapping

| GitHub construct | GitLab equivalent | Difficulty |
|---|---|---|
| `on: workflow_dispatch` + `type: choice` | `spec:inputs` with `options:` (17.x) or `variables` on Run-pipeline form | Easy |
| `on: push: branches/tags` | `rules:` on `$CI_COMMIT_BRANCH` / `$CI_COMMIT_TAG` | Easy |
| `jobs.<x>.outputs` | `artifacts:reports:dotenv` + `needs:` | Medium |
| `$GITHUB_ENV` (19×) | plain `export` inside one script, or dotenv artifact across jobs | Medium |
| `$GITHUB_OUTPUT` (20×) | no per-step outputs — restructure into shell vars / dotenv | **Medium-hard** |
| `$GITHUB_PATH` (2×) | `export PATH=` in the same script | Easy |
| `$GITHUB_WORKSPACE` (38×) | `$CI_PROJECT_DIR` (sed-replaceable) | Easy |
| `actions/checkout` | implicit clone (`GIT_STRATEGY`/`GIT_DEPTH`) | Easy |
| `actions/upload-artifact` / `download-artifact` + glob `pattern:` | `artifacts:paths` + `needs: [job]`; **no glob patterns** — enumerate | Medium |
| `uses: ./.github/actions/*` (composite) | **no equivalent.** Convert each to `ci/steps/*.sh`, call from YAML; reuse via `!reference` | **Hard (bulk of work)** |
| `strategy: matrix` + `fromJson(file)` | `parallel:matrix` (static at parse time) — needs parent/child pipeline if runtime-generated | Medium |
| `if: contains(inputs.feature_set,'SUSFS')` | `rules: if: $FEATURE_SET =~ /SUSFS/` | Easy |
| `if: always()` | `when: always` | Easy |
| `timeout-minutes: 60` | `timeout: 90m` (but see §5 caps) | Easy |
| `secrets: inherit` | CI/CD variables, no plumbing | Easy |
| `${{ github.token }}` | `$CI_JOB_TOKEN` (limited) → use a Project Access Token | Medium |
| `gh api repos/.../tags` | `GET /projects/:id/repository/tags` | Easy |
| `softprops/action-gh-release` + `files:` | `release:` keyword — but **release assets must be links**, files go to Generic Package Registry first | **Medium-hard** |
| `endersonmenezes/free-disk-space` | bake it into your Docker image; `rmz` hack not needed | Easy |
| `artifacts:name: ${{ steps.x.outputs.file }}` | not script-computable; use matrix vars / `$CI_JOB_NAME` | Minor loss |

---

## 4. Specific hazards found in this repo

1. **`$GITHUB_OUTPUT` coupling is the main refactor.** `steps.parse.outputs.*` (22 refs)
   and `steps.extract.outputs.*` (8 refs) feed both `with:` inputs and artifact names.
   In GitLab these become a dotenv artifact from a `prepare` job plus shell vars
   inside the build job. Must be done before anything else works.
2. **Cross-action env chaining.** `susfs` exports `SUSFS_VERSION`; `susfs-patches`
   reads `${{ env.SUSFS_VERSION }}` in a *different* action. `download-kernel`'s
   `SUBLEVEL` is read by `susfs-patches`. All of these must land in one job's shell,
   or be threaded via dotenv. Easy to break silently — `set -u` will catch it.
3. **`patch -p1 < … || true`** in `susfs` masks failures. GitLab runs `script:` with
   `set -e`; keep the `|| true` literally or you'll get a spurious failure.
4. **`AVD-6.12.38-android16-5` branch name looks wrong.** `repo init -b
   common-android16-6.12-5` — AOSP uses `common-android16-6.12-<YYYY-MM>`. If this
   is intentional (QPR-style suffix), fine; otherwise `download-kernel` will fail on
   the very first step of target 2. **Verify before writing any YAML.**
5. **No `android16`/`6.12` branch in `susfs-patches`.** Target 2 gets zero SUBLEVEL
   fixups today. Probably works, but this is the step most likely to break on a
   sublevel bump — and there's no guard saying so.
6. **Dead code to drop:** `apply-kernel-branding` is entirely `if: false`;
   `Apply ABI Compare Bypass` is `if: false`. Two whole steps vanish.
7. **`clean-kernel-flags` runs `git commit` inside `kernel/common`.** Works on GitLab
   but needs `user.email`/`user.name` and a non-readonly HEAD; keep `GIT_STRATEGY: clone`.
8. **`avd.yml` is 2× copy-paste of ~250 lines.** Porting it as-is doubles the
   maintenance. Use one hidden template job + `parallel:matrix` over the 2 targets
   plus a `debian_suffix`/`sublevel` var — target-specific fixups stay in `rules`.
9. **Release assets.** GitHub attaches `release-assets/*` directly. GitLab Releases
   only take asset *links*. You need: build → `artifacts` → upload to Generic
   Package Registry → `release:` linking those URLs. Extra job, extra token scope.
10. **Cache ceiling: 5 GB compressed** per GitLab cache archive. Bazel's `out/` is
    tens of GB. A bazel disk cache across runs is *not* feasible on SaaS GitLab;
    only `--disk_cache` of a curated subset, or a self-hosted runner with a
    persistent volume.

---

## 5. Platform limits that decide the architecture

| | GitHub `ubuntu-latest` | GitLab SaaS `saas-linux-small` (free default) | `saas-linux-medium` | `saas-linux-large` (Premium) |
|---|---|---|---|---|
| vCPU / RAM | 4 / 16 GB | 2 / 8 GB | 4 / 16 GB | 8 / 32 GB |
| Disk | ~14 GB raw → ~40-50 GB after `free-disk-space` | **25 GB** | 50 GB | 100 GB |
| Job timeout | 6 h | 60 min cap (free tier) | 60 min | 60 min–3 h (plan-dependent) |

Consequences:

- The current pipeline only fits because `free-disk-space` reclaims ~30 GB. On the
  **25 GB free runner an AOSP GKI bazel build will not fit** — expect `ENOSPC`
  during `repo sync` or at the bazel link stage.
- Minimum viable GitLab setup: **`saas-linux-medium` (50 GB) is marginal,
  `saas-linux-large` (100 GB) is comfortable**, or a self-hosted runner with
  ≥150 GB SSD. A self-hosted runner is also the only way to get a persistent bazel
  cache and cuts repeat builds from ~50 min to ~15 min.
- Plan for `timeout: 90m` and verify your tier allows it before assuming a cold
  build finishes in one job.

**This is a cost/policy decision, not a code decision — resolve it before coding.**

---

## 6. Work breakdown & estimate

Assumes an engineer comfortable with kernel builds and CI, but new to GitLab CI.

### Option A — AVD-only (2 targets) — recommended

| # | Task | Optimistic | Realistic |
|---|------|-----------:|----------:|
| 1 | Recon, runner/tier decision, token scopes | 2 h | 2 h |
| 2 | Build image (`Dockerfile`: `repo`, bazel deps, clang, rust, `patch`, `jq`) | 4 h | 6 h |
| 3 | Pipeline skeleton: stages, `parallel:matrix` ×2, `prepare` job + dotenv hand-off | 3 h | 4 h |
| 4 | `fetch-commits` → `ci/steps/fetch-commits.sh` | 2 h | 2 h |
| 5 | `download-kernel` → `ci/steps/sync-kernel.sh` (+ fix hazard #4) | 3 h | 5 h |
| 6 | `wksu` + `susfs` + `susfs-patches` → scripts; thread `SUSFS_VERSION`/`SUBLEVEL` | 5 h | 7 h |
| 7 | `configure-kernel` + `clean-kernel-flags` (drop 2 dead steps) | 3 h | 3 h |
| 8 | Bazel build step + artifact collection (`Image`, `initramfs.img`, `.rej` scan) | 4 h | 6 h |
| 9 | Artifacts wiring: 2 build jobs → rej aggregation job | 3 h | 3 h |
| 10 | Release job: PAT, tag generation, Generic Package Registry upload, `release:` | 4 h | 6 h |
| 11 | **First green end-to-end run + fix loop** (45–70 min per iteration) | 8 h | 16 h |
| 12 | Docs, README badge, `.vscode`, delete `.github/` | 2 h | 2 h |
| | **Total engineering** | **43 h** | **62 h** |

**≈ 45–60 engineer-hours (6–8 working days)**, plus 8–20 h of *waiting* on
pipeline runs that can overlap with other work.

### Option B — full repository (all 11 GKI configs + AnyKernel3 + BBG + variants)

| Added scope | Hours |
|---|---|
| `build.yml`: AnyKernel3 packaging, glibc-2.38 fix, 6.6.50 fix, bypass, ABI, ashmem, vTomsonek/hakan | +16–24 |
| `prepare.yml`: runtime JSON → matrix ⇒ parent/child pipeline (`trigger: include: artifact`) | +4–6 |
| `main.yml`: 11 configs, `rej` aggregator, cross-config release validation | +8–10 |
| `telegram-notify` | +3–4 |
| Version-specific kernel debugging across 7 kernel/Android combos | +20–40 |
| **Total** | **100–135 h ≈ 13–17 working days** |

**Trimming to the two AVD targets saves ~50–55% of the effort**, and — more
importantly — removes almost all of the *unpredictable* cost (per-kernel-version
patch-fixup debugging). The remaining work is deterministic CI plumbing.

### Suggested sequencing (to de-risk)

1. Prove the *build* on the target runner **before** writing YAML: run the raw
   `repo init` / `repo sync` / patch sequence / `tools/bazel build` in a shell on
   the chosen runner. If it doesn't fit in disk/time, stop — change the runner.
2. Then build the pipeline bottom-up: `sync-kernel` → build → artifacts → release.
3. Keep each `ci/steps/*.sh` runnable standalone (`WORKSPACE=… ./sync-kernel.sh`)
   so failures are debuggable without a 50-minute pipeline round-trip. This is
   worth the extra hour; it saves several.

---

## 7. Concrete skeleton (illustrative)

```yaml
# .gitlab-ci.yml  — AVD-only, 2 targets
stages: [prepare, build, publish]

default:
  image: registry.example.com/gki-builder:1
  tags: [gki-large]           # >=100 GB disk
  timeout: 90m
  interruptible: true

variables:
  GIT_DEPTH: "1"
  KSU_REF: ""                 # optional override

.avd_targets:
  parallel:
    matrix:
      - AVD_TARGET: ["6.1.157-android14-2025-12"]
      - AVD_TARGET: ["6.12.38-android16-5"]

prepare:
  stage: prepare
  script:
    - ./ci/steps/fetch-commits.sh > versions.env
  artifacts:
    reports: { dotenv: versions.env }
    paths: [versions.env]

build:avd:
  extends: .avd_targets
  stage: build
  needs: [prepare]
  name: "AVD-$AVD_TARGET"
  script:
    - set -eu
    - . ./versions.env
    - ./ci/steps/parse-version.sh "$AVD_TARGET" >> build.env && . ./build.env
    - ./ci/steps/sync-kernel.sh
    - ./ci/steps/wksu.sh
    - ./ci/steps/susfs.sh
    - ./ci/steps/susfs-patches.sh
    - ./ci/steps/configure-kernel.sh
    - ./ci/steps/clean-flags.sh
    - ./ci/steps/build-bazel.sh
    - ./ci/steps/collect.sh
  artifacts:
    name: "$AVD_TARGET-AVD"
    paths: [avd-artifacts/]
    reports:
      dotenv: build.env
    expire_in: 1 week

publish:
  stage: publish
  rules:
    - if: '$CI_COMMIT_TAG =~ /^v/'
    - if: '$RELEASE_TYPE && $RELEASE_TYPE != "Actions"'
  needs: [build:avd]
  script:
    - ./ci/steps/upload-packages.sh      # -> Generic Package Registry
    - ./ci/steps/create-release.sh       # -> release: / Releases API with asset links
```

Note `artifacts:name` uses the matrix var, not a script-computed value — that's
the §3 last-row workaround; the authoritative filename still ends up in
`build.env` / the job log.

---

## 8. Open decisions to resolve first

1. **Runner class** — SaaS `large` (paid) vs self-hosted? Blocks everything.
2. **Is `common-android16-6.12-5` a real branch?** (hazard #4)
3. **Release assets** — Generic Package Registry links acceptable, or do you need
   direct file attachments (→ self-hosted + custom GitLab pages, or keep GitHub
   for releases and only build on GitLab)?
4. **Keep a GitHub mirror?** Dual-maintaining `.github/` and `.gitlab-ci.yml`
   roughly doubles future maintenance; recommend deleting `.github/` after cutover.
5. **Tag/release authority** — `CI_JOB_TOKEN` vs a Project Access Token (needs
   `api` scope for tag listing + release creation).
