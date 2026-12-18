# Shell Startup, Package Caches, and Git Speed

Use when interactive shell startup exceeds ~150 ms, `~/node_modules` exists accidentally, package caches bloat disk/inodes, or `git status` is sluggish.

## Shell startup (`zsh`)

Every interactive shell or terminal tab an agent opens pays startup latency. Compare `zsh -i -c exit` against `zsh -c exit` (from [baseline.sh](../scripts/baseline.sh)). To pinpoint the culprit:

```bash
zsh -i -c 'zmodload zsh/zprof; source ~/.zshrc; zprof | head -n 20'
```

Back up `~/.zshenv` and `~/.zshrc` to the rollback directory before editing.

### Pure-zsh `nvm` resolver + lazy loader

When `nvm.sh` is the bottleneck, resolve the default/LTS Node binary in `~/.zshenv` using pure zsh builtins (zero subprocesses, works in non-interactive agent shells too) and lazy-load `nvm` in `~/.zshrc` on first invocation:

```zsh
# ~/.zshenv — put default Node on PATH without sourcing nvm.sh on every shell.
export NVM_DIR="$HOME/.nvm"
() {
  emulate -L zsh -o extendedglob
  local version dir
  [[ -r $NVM_DIR/alias/default ]] && version=$(<"$NVM_DIR/alias/default")
  if [[ $version == 'lts/*' && -r "$NVM_DIR/alias/lts/*" ]]; then
    version=$(<"$NVM_DIR/alias/lts/*")
  fi
  if [[ $version == lts/[a-z]## && -r $NVM_DIR/alias/$version ]]; then
    version=$(<"$NVM_DIR/alias/$version")
  fi
  version=${version#v}
  local -a installed
  installed=("$NVM_DIR"/versions/node/v<->.<->.<->(N/nOn))
  for dir in "${installed[@]}"; do
    [[ ${dir:t}. == "v$version."* && -x $dir/bin/node ]] || continue
    path=("$dir/bin" "${(@)path:#$dir/bin}")
    return
  done
  dir=$installed[1]
  [[ -n $dir && -x $dir/bin/node ]] && path=("$dir/bin" "${(@)path:#$dir/bin}")
}
```

```zsh
# ~/.zshrc — load full nvm only when explicitly invoked.
nvm() {
  unfunction nvm
  . "$NVM_DIR/nvm.sh"
  [[ -s "$NVM_DIR/bash_completion" ]] && . "$NVM_DIR/bash_completion"
  nvm "$@"
}
```

Deduplicate any repeated `PATH` entries (e.g., `~/.local/bin`, `/opt/homebrew/bin`). Apply the same resolve-default + lazy-load pattern for `pyenv`, `rbenv`, `conda`, or `sdkman` when they dominate `zprof`.

**Verify:** Confirm both `zsh -i -c exit` and `zsh -c exit` medians stay fast (target `< 50 ms` interactive, `< 15 ms` non-interactive), and verify core tools (`node`, `npm`, `npx`, `git`, `python3`, `uv`, etc.) resolve directly without loading `nvm`.

## Accidental home-directory Node files

Check `~/package.json`, `~/package-lock.json`, `~/node_modules`, `~/pnpm-lock.yaml`, and `~/yarn.lock`. Accidental `npm install` in `$HOME` confuses module resolution across tools. Back up the manifest files to the rollback directory, then remove them.

## Safe package cache pruning (Phase 2)

| Manager | Safe command | Notes |
|---|---|---|
| `uv` | `uv cache prune` | Preserves active APFS clonefile-linked entries; often drops 1M+ stale files and tens of GiB. |
| `npm` | `npm cache clean --force` | Leave `~/.npm/_npx` unless approved; report its size. |
| `pnpm` | `pnpm store prune` | Removes unreferenced store files. |
| `Homebrew` | `brew cleanup --prune=14` | Drops old formula downloads while keeping recent ones. |
| `yarn` | `yarn cache clean` | Only if cache is sizeable. |

Keep `~/Library/Developer/Xcode/DerivedData` and Xcode simulator runtimes (`xcrun simctl runtime list`) behind the Phase 3 gate. After any prune that removes hundreds of thousands of files, confirm `fseventsd` RSS stayed flat (see [daemons-and-spotlight.md](daemons-and-spotlight.md)).

## Git status speed

Enable **repo-local** untracked cache on active repositories and compare 5-run median `git status` before and after:

```bash
git -C "$REPO" config core.untrackedCache true
```

Keep `core.fsmonitor` disabled globally on machines hosting dozens of linked worktrees — each watched repository keeps a background daemon and file-watcher load alive. Enable it repo-local only on a single very large monorepo, and verify daemon memory afterward.
