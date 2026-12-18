# Shell Startup, Caches, and Git Speed

Use when interactive shell startup exceeds ~150 ms, package or build caches bloat disk/inodes, or `git status` is sluggish.

## Shell startup

Every interactive shell or terminal tab an agent spawns pays startup latency. Compare interactive vs. non-interactive medians from [baseline.sh](../scripts/baseline.sh). Back up dotfiles to `$LOG` before editing.

### Profile by shell

- **`zsh`** (use `-dfi` so `~/.zshrc` is sourced *once*, not twice):
  ```bash
  zsh -dfi -c 'zmodload zsh/zprof; [[ -r ~/.zshenv ]] && source ~/.zshenv; [[ -r ~/.zshrc ]] && source ~/.zshrc; zprof | head -n 20'
  ```
- **`fish`:** `PROF=$(mktemp) && fish --profile-startup "$PROF" -i -c exit && sort -nk2 "$PROF" | tail -n 20; rm -f "$PROF"`
- **`bash`:** `PS4='+ $(perl -MTime::HiRes=time -e "printf \"%.3f\", time") ' bash -x -i -c exit 2>&1 | head -n 40` (uses `perl` instead of `date +%N` for portability across older macOS releases).

### Common culprits and fixes

- **Version managers (`nvm`, `pyenv`, `rbenv`, `conda`, `sdkman`, `asdf`):** Resolve the default binary on `PATH` without booting the manager on every subshell, and lazy-load the shell function on first call (or switch to a fast native manager such as `fnm`, `mise`, or `volta`).
- **Oh My Zsh & frameworks:** Drop unused plugins, disable blocking auto-update checks (`DISABLE_AUTO_UPDATE=true`), and skip duplicate `compinit` security scans by caching `.zcompdump` once per day (`autoload -Uz compinit; compinit -C` when fresh).
- **Repeated `eval "$(brew shellenv)"`, `direnv`, `starship`, or `thefuck`:** Cache static `eval` output or run it only in interactive login shells; keep `~/.zshenv` free of subprocesses so non-interactive agent commands stay under ~15 ms.
- **Duplicate `PATH` entries:** In `zsh`, `typeset -U path PATH` deduplicates automatically.

### Example: pure-zsh `nvm` resolver + lazy loader

When `nvm.sh` dominates `zprof`, resolve the default/LTS Node binary in `~/.zshenv` using pure zsh builtins (zero subprocesses) and lazy-load `nvm` in `~/.zshrc`:

```zsh
# ~/.zshenv
export NVM_DIR="$HOME/.nvm"
() {
  emulate -L zsh -o extendedglob
  local version dir
  [[ -r $NVM_DIR/alias/default ]] && version=$(<"$NVM_DIR/alias/default")
  [[ $version == 'lts/*' && -r "$NVM_DIR/alias/lts/*" ]] && version=$(<"$NVM_DIR/alias/lts/*")
  [[ $version == lts/[a-z]## && -r "$NVM_DIR/alias/$version" ]] && version=$(<"$NVM_DIR/alias/$version")
  version=${version#v}
  local -a installed=("$NVM_DIR"/versions/node/v<->.<->.<->(N/nOn))
  for dir in "${installed[@]}"; do
    [[ ${dir:t}. == "v$version."* && -x $dir/bin/node ]] || continue
    path=("$dir/bin" "${(@)path:#$dir/bin}"); return
  done
  dir=$installed[1]
  [[ -n $dir && -x $dir/bin/node ]] && path=("$dir/bin" "${(@)path:#$dir/bin}")
  return 0
}
```

```zsh
# ~/.zshrc
nvm() {
  unfunction nvm
  . "$NVM_DIR/nvm.sh"
  [[ -s "$NVM_DIR/bash_completion" ]] && . "$NVM_DIR/bash_completion"
  nvm "$@"
}
```

**Verify:** Re-measure both interactive and non-interactive medians (target `< 50 ms` interactive, `< 15 ms` non-interactive) and confirm core tools (`node`, `python3`, `git`, `brew`, language toolchains) resolve directly without triggering the lazy wrapper.

## Safe package and build cache pruning (Phase 2)

Run only commands for ecosystems actually present and large in `baseline.sh --caches`:

| Ecosystem | Safe command | Notes |
|---|---|---|
| `uv` | `uv cache prune` | Keeps active APFS clonefile-linked entries; often drops 1M+ stale files. |
| `pip` / `poetry` | `pip cache purge` / `poetry cache clear . --all -n` | Safe re-downloadable wheels (`-n` avoids interactive prompts). |
| `npm` / `pnpm` / `yarn` / `bun` | `npm cache clean --force`, `pnpm store prune`, `yarn cache clean`, `bun pm cache rm` | Leave `~/.npm/_npx` unless approved; report its size. |
| `Homebrew` | `brew cleanup --prune=14` | Drops old downloads while keeping recent versions. |
| `Go` | `go clean -cache` | Add `-modcache` only with approval (forces re-download of all modules). |
| `Rust` | `cargo cache -a` (if installed) or `cargo clean` inside stale repos | Keep `target/` removal in *active* repos gated; consider `sccache` or shared `CARGO_TARGET_DIR` across worktrees. |
| `JVM` | `rm -rf ~/.gradle/caches/build-cache-*` (gated if full `~/.gradle` / `~/.m2`) | Re-downloaded on next build; inspect `du -sh` first. |
| `CocoaPods` / `SwiftPM` | `pod cache clean --all` | Only if large. |

Also check for accidental home-directory `~/node_modules` and `~/package*.json` (back up manifests to `$LOG` before removing). Keep **Xcode `DerivedData`**, **Archives**, **iOS DeviceSupport**, **simulator runtimes** (`xcrun simctl runtime list`), **Playwright/Cypress browser caches** (`~/Library/Caches/ms-playwright`), and **AI model caches** (`~/.cache/huggingface`, `~/.ollama/models`, `~/.lmstudio/models`) behind the Phase 3 gate.

After any prune removing hundreds of thousands of files, re-check `fseventsd` RSS (see [daemons-and-spotlight.md](daemons-and-spotlight.md)).

## Git status speed

Enable **repo-local** untracked cache on active repositories and benchmark 5-run median `git status` before and after:

```bash
git -C "$REPO" config core.untrackedCache true
```

Keep `core.fsmonitor` disabled globally on machines hosting dozens of linked worktrees — each watched repository spawns a background daemon and file-watcher load. Enable it repo-local only on a single very large monorepo, and verify daemon memory afterward.
