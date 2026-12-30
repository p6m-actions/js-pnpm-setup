-- Proofs for scripts/pnpm-setup.sh and the steps in action.yml that run it.
--
-- Each proof runs one phase of the script in a scratch project with fake `npm` and `pnpm` first on
-- PATH. Each fake appends one line per call to $FAKE_LOG: its name, the directory it ran in, then
-- its arguments, joined by the unit separator (\31) so an argument with spaces stays one field.
-- `pnpm config get cacheFolder` prints $FAKE_CACHE_DIR. `jq` is the real one.
--
-- SETUP_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken one).

local SCRIPT = os.getenv("SETUP_SCRIPT") or (prova.root .. "/scripts/pnpm-setup.sh")
local D = "docs/design/setup.md#"

local function fake(name)
  return table.concat({
    "#!/usr/bin/env bash",
    "( IFS=$'\\037'; printf '%s\\n' \"" .. name .. "$IFS$PWD$IFS$*\" ) >> \"$FAKE_LOG\"",
    "if [ \"$*\" = \"config get cacheFolder\" ]; then echo \"${FAKE_CACHE_DIR:-}\"; fi",
    "exit 0",
  }, "\n") .. "\n"
end

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function joined(list, from)
  return table.concat(list, " ", from or 1)
end

-- A scratch project with the fakes on PATH.
local function world(t)
  local root = t:tempdir("world")
  local w = { root = root, project = root .. "/project", bin = root .. "/bin", log = root .. "/calls.log" }
  fs.mkdir(w.project)
  fs.mkdir(w.bin)
  for _, name in ipairs({ "npm", "pnpm" }) do
    fs.write(w.bin .. "/" .. name, fake(name))
    shell.run({ "chmod", "+x", w.bin .. "/" .. name }, { check = true })
  end
  fs.write(w.log, "")

  function w.file(name, content) fs.write(w.project .. "/" .. name, content) end

  -- Run one phase. env: INPUT_* and FAKE_* overrides.
  function w.run(phase, env)
    local output = root .. "/github_output"
    fs.write(output, "")
    local e = {
      PATH = w.bin .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      GITHUB_OUTPUT = output,
      FAKE_LOG = w.log,
    }
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT, phase }, { cwd = w.project, env = e, merge_stderr = true, timeout = "30s" })
    local out = {}
    for _, l in ipairs(lines(fs.read(output))) do
      local k, v = l:match("^([%w_%-]+)=(.*)$")
      if k then out[k] = v end
    end
    return { code = r.code, log = r.stdout, out = out }
  end

  -- Every fake call so far: { name, dir, args... }.
  function w.calls()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = split(l, "\31") end
    return out
  end

  return w
end

local function opts(covers)
  return { requires = { "bash", "jq" }, covers = covers }
end

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml runs each step, in order, under its condition", opts({ D .. "steps-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")

  local order = {}
  for step in action:gmatch("\n    %- name: ([^\n]+)") do order[#order + 1] = step end
  t:expect(table.concat(order, " | ")):equals(table.concat({
    "Resolve toolchain versions from the repository", "Setup NodeJS", "Install pnpm",
    "Get pnpm cache directory path", "Cache pnpm store", "Cache project dependencies",
    "Install dependencies",
  }, " | "))

  local phases = {}
  for phase in action:gmatch('scripts/pnpm%-setup%.sh" ([%a%-]+)') do phases[#phases + 1] = phase end
  t:expect(joined(phases)):equals("toolchain install-pnpm cache-dir install")

  for run in action:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end

  local function block(name)
    local s = action:find("    %- name: " .. name:gsub("%p", "%%%0"))
    local e = action:find("\n    %- name:", s + 1) or #action
    return action:sub(s, e)
  end
  local toolchain = block("Resolve toolchain versions from the repository")
  t:expect(toolchain):contains("id: toolchain")
  t:expect(toolchain):contains("working-directory: ${{ inputs.project-path }}")
  t:expect(toolchain):contains("INPUT_NODE_VERSION: ${{ inputs.node-version }}")
  local node = block("Setup NodeJS")
  t:expect(node):contains("uses: actions/setup-node@v5")
  t:expect(node):contains("node-version: ${{ steps.toolchain.outputs.node-version }}")
  t:expect(node):contains("package-manager-cache: false")
  local pnpm = block("Install pnpm")
  t:expect(pnpm):contains("INPUT_PNPM_SPEC: ${{ steps.toolchain.outputs.pnpm-spec }}")
  t:expect(pnpm, "install-pnpm runs in the repository root"):never():contains("working-directory")
  t:expect(block("Get pnpm cache directory path")):contains("id: pnpm-cache-dir-path")
  local install = block("Install dependencies")
  t:expect(install):contains(
    "if: inputs.install-dependencies == 'true' && steps.pnpm-cache.outputs.cache-hit != 'true'")
  t:expect(install):contains("working-directory: ${{ inputs.project-path }}")
  for _, name in ipairs({ "Resolve toolchain versions from the repository", "Install pnpm",
    "Get pnpm cache directory path" }) do
    t:expect(block(name), name .. " runs unconditionally"):never():contains("if:")
  end
end)

-- ── the Node.js version ──────────────────────────────────────────────────────────────────────

prova.test("an explicit node-version wins over every declaration", opts({ D .. "node-from-input" }), function(t)
  local w = world(t)
  w.file(".nvmrc", "18\n")
  w.file(".node-version", "19\n")
  w.file("package.json", '{"engines":{"node":">=20"}}\n')
  local r = w.run("toolchain", { INPUT_NODE_VERSION = "24.1.0" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.out["node-version"]):equals("24.1.0")
end)

prova.test(".nvmrc, then .node-version, then engines.node", opts({ D .. "node-from-project" }), function(t)
  local w = world(t)
  w.file("package.json", '{"engines":{"node":">=20 <23"}}\n')
  local r = w.run("toolchain", { INPUT_NODE_VERSION = "" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.out["node-version"], "engines.node, a range"):equals(">=20 <23")

  w.file(".node-version", "  21.7.3 \r\n")
  t:expect(w.run("toolchain", { INPUT_NODE_VERSION = "" }).out["node-version"], ".node-version"):equals("21.7.3")

  w.file(".nvmrc", "\tv20.11.1\n")
  t:expect(w.run("toolchain", { INPUT_NODE_VERSION = "" }).out["node-version"], ".nvmrc"):equals("v20.11.1")
end)

prova.test("with nothing declared, Node is 22", opts({ D .. "node-default" }), function(t)
  local w = world(t)
  local r = w.run("toolchain", { INPUT_NODE_VERSION = "" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.out["node-version"]):equals("22")
  w.file("package.json", '{"name":"app"}\n')
  r = w.run("toolchain", { INPUT_NODE_VERSION = "" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.out["node-version"]):equals("22")
end)

-- ── pnpm ─────────────────────────────────────────────────────────────────────────────────────

prova.test("packageManager pins pnpm; anything else installs the latest", opts({ D .. "pnpm-from-package-manager" }), function(t)
  local w = world(t)
  t:expect(w.run("toolchain", {}).out["pnpm-spec"], "no package.json"):equals("pnpm")
  w.file("package.json", '{"packageManager":"yarn@4.1.0"}\n')
  t:expect(w.run("toolchain", {}).out["pnpm-spec"], "another package manager"):equals("pnpm")
  w.file("package.json", '{"packageManager":"pnpm@9.15.4+sha512.abc"}\n')
  local r = w.run("toolchain", {})
  t:expect(r.out["pnpm-spec"]):equals("pnpm@9.15.4+sha512.abc")

  local r2 = w.run("install-pnpm", { INPUT_PNPM_SPEC = r.out["pnpm-spec"] })
  t:expect(r2.code, r2.log):equals(0)
  local calls = w.calls()
  t:expect(#calls):equals(1)
  t:expect(calls[1][1]):equals("npm")
  t:expect(joined(calls[1], 3)):equals("install -g pnpm@9.15.4+sha512.abc")
end)

prova.test("pnpm-cache-dir is what pnpm reports", opts({ D .. "cache-dir-output" }), function(t)
  local w = world(t)
  local r = w.run("cache-dir", { FAKE_CACHE_DIR = "/home/runner/.cache/pnpm store" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.out.dir):equals("/home/runner/.cache/pnpm store")
  t:expect(joined(w.calls()[1], 3)):equals("config get cacheFolder")
end)

-- ── caching and installing ───────────────────────────────────────────────────────────────────

prova.test("the two caches' paths and keys", opts({ D .. "cache-keys" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  t:expect(action):contains(table.concat({
    "      with:",
    "        path: ${{ steps.pnpm-cache-dir-path.outputs.dir }}",
    "        key: ${{ runner.os }}-pnpm-store-${{ hashFiles('**/pnpm-lock.yaml') }}",
    "        restore-keys: |",
    "          ${{ runner.os }}-pnpm-store-",
  }, "\n"))
  t:expect(action):contains(table.concat({
    "      id: pnpm-cache",
    "      with:",
    "        path: ${{ inputs.project-path }}/node_modules",
    "        key: ${{ runner.os }}-pnpm-${{ inputs.project-path }}-${{ hashFiles(format('{0}/pnpm-lock.yaml', inputs.project-path)) }}-${{ hashFiles(format('{0}/package-lock.json', inputs.project-path)) }}",
    "        restore-keys: |",
    "          ${{ runner.os }}-pnpm-${{ inputs.project-path }}-",
  }, "\n"))
  t:expect(action):contains("cache-hit:\n    description: \"Whether the cache was hit\"\n    value: ${{ steps.pnpm-cache.outputs.cache-hit }}")
  t:expect(action):contains("pnpm-cache-dir:\n    description: \"PNPM cache directory path\"\n    value: ${{ steps.pnpm-cache-dir-path.outputs.dir }}")
end)

prova.test("install runs pnpm install, bare, where it is run", opts({ D .. "install-when-needed" }), function(t)
  local w = world(t)
  local r = w.run("install", {})
  t:expect(r.code, r.log):equals(0)
  local calls = w.calls()
  t:expect(#calls):equals(1)
  t:expect(calls[1][1]):equals("pnpm")
  t:expect(calls[1][2]):contains("/project")
  t:expect(joined(calls[1], 3)):equals("install")
end)
