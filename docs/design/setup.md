# Setup

This document specifies what `js-pnpm-setup` does with its inputs: how it picks the Node.js and
pnpm versions, the commands it runs, and the outputs and cache keys it sets. The logic is
`scripts/pnpm-setup.sh`, one phase per bash step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/setup.prova.lua`. The proofs run the script in a scratch project with fake `npm` and `pnpm`
binaries first on `PATH`; the fakes record every command they're given. `jq` is the real one, as
on the runner.

Three steps are delegated and not proven here: `actions/setup-node` installs Node.js, and two
`actions/cache` steps save and restore the pnpm store and `node_modules`. What the proofs pin down
is what the action hands them.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs, in this order: the toolchain phase in `project-path`; `actions/setup-node` with
the Node.js version that phase resolved and `package-manager-cache: false`; the install-pnpm phase;
the cache-dir phase; the pnpm store cache; the `node_modules` cache; then the install phase in
`project-path`, when `install-dependencies` is `true` and the `node_modules` cache missed. Each bash
step hands its inputs to the script through `INPUT_*` environment variables and interpolates none
into its `run` line.

## The Node.js version

<!-- claim: node-from-input -->
A non-empty `node-version` is the Node.js version, whatever the project declares.

<!-- claim: node-from-project -->
With `node-version` empty, the version is the first the project declares, in this order:
`.nvmrc`, then `.node-version` (each with whitespace removed), then `engines.node` in
`package.json`, which may be a range.

<!-- claim: node-default -->
When the project declares no version, it is `22`.

## pnpm

<!-- claim: pnpm-from-package-manager -->
When `package.json` has a `packageManager` of the form `pnpm@VERSION`, the action runs
`npm install -g pnpm@VERSION`. Otherwise, including when `packageManager` names another package
manager, it runs `npm install -g pnpm`.

<!-- claim: cache-dir-output -->
The `pnpm-cache-dir` output is what `pnpm config get cacheFolder` prints.

## Caching and installing

<!-- claim: cache-keys -->
The pnpm store cache saves the `pnpm-cache-dir` directory under the key
`OS-pnpm-store-HASH`, where `HASH` hashes every `pnpm-lock.yaml` in the repository, and restores
from any key starting `OS-pnpm-store-`. The `node_modules` cache saves `PROJECT/node_modules` under
`OS-pnpm-PROJECT-LOCKHASH-NPMLOCKHASH`, hashing the project's `pnpm-lock.yaml` and
`package-lock.json`, and restores from any key starting `OS-pnpm-PROJECT-`. The `cache-hit` output
is that cache's `cache-hit`.

<!-- claim: install-when-needed -->
The install phase runs `pnpm install` in `project-path`, with no other arguments.
