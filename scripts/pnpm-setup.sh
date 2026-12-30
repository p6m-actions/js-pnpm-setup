#!/usr/bin/env bash
# The logic of p6m-actions/js-pnpm-setup, one phase per invocation:
#
#   pnpm-setup.sh toolchain | install-pnpm | cache-dir | install
#
# action.yml runs each phase as its own step; toolchain and install run in `project-path`. Inputs
# arrive as INPUT_* environment variables, never interpolated into the script:
#
#   INPUT_NODE_VERSION  explicit Node.js version; empty honors the project's declaration
#   INPUT_PNPM_SPEC     what `npm install -g` installs, from the toolchain phase's pnpm-spec
#
# Outputs go to $GITHUB_OUTPUT. The specification is docs/design/setup.md.
set -eo pipefail

output="${GITHUB_OUTPUT:-/dev/null}"
phase="${1:-}"

case "$phase" in
  toolchain)
    # Node: explicit input > .nvmrc > .node-version > package.json engines.node > 22.
    node_version="${INPUT_NODE_VERSION:-}"
    if [ -z "$node_version" ] && [ -f .nvmrc ]; then
      node_version=$(tr -d ' \t\r\n' < .nvmrc)
      echo "Node version from .nvmrc: $node_version"
    fi
    if [ -z "$node_version" ] && [ -f .node-version ]; then
      node_version=$(tr -d ' \t\r\n' < .node-version)
      echo "Node version from .node-version: $node_version"
    fi
    if [ -z "$node_version" ] && [ -f package.json ]; then
      node_version=$(jq -r '.engines.node // empty' package.json)
      [ -n "$node_version" ] && echo "Node version from package.json engines.node: $node_version"
    fi
    if [ -z "$node_version" ]; then
      node_version="22"
      echo "No declaration found — defaulting to Node $node_version"
    fi
    echo "node-version=$node_version" >> "$output"

    # pnpm: package.json packageManager (the app's own pin, what corepack would use) > latest.
    pnpm_spec="pnpm"
    if [ -f package.json ]; then
      pm=$(jq -r '.packageManager // empty' package.json)
      case "$pm" in
        pnpm@*) pnpm_spec="$pm"; echo "pnpm version from package.json packageManager: $pm" ;;
      esac
    fi
    echo "pnpm-spec=$pnpm_spec" >> "$output"
    ;;

  install-pnpm)
    npm install -g "${INPUT_PNPM_SPEC:-}"
    ;;

  cache-dir)
    echo "dir=$(pnpm config get cacheFolder)" >> "$output"
    ;;

  install)
    pnpm install
    ;;

  *)
    echo "usage: pnpm-setup.sh toolchain|install-pnpm|cache-dir|install" >&2
    exit 2
    ;;
esac
