-- A project picker over ghq: alt+cmd+p lists every repository ghq manages,
-- Enter goes to its session, and starts one in that folder when there is
-- none. One session per project, named after the repository.
--
-- ghq is the whole index: `ghq list -p` prints one absolute path per line
-- and takes about 30 ms, so the picker opens with its items already built
-- and nothing needs to be cached or remembered.
--
-- The action runs where the client's configuration file runs, which is the
-- client's own server, not always the machine holding the focused pane: the
-- client on the Air, in a session on the Pro, runs it on the Air. rex.exec
-- stays there, so ghq would be looked for on the wrong machine. Only
-- rex.call, rex.session and rex.block.call follow the pane, and ctx.server
-- names the server that holds it. So when the pane belongs to another
-- server, that server lists its own projects and the picker stays where the
-- person is.

local SHELL = "com.superlogical.terminal.shell"

-- The server inherits the environment of the app that started it, not the
-- login shell's, so a ghq installed by a version manager is not on its
-- PATH. The usual places are tried after PATH itself; the first that runs
-- is kept.
local GHQ = {
  "ghq",
  "~/.local/share/mise/shims/ghq",
  "~/go/bin/ghq",
  "/opt/homebrew/bin/ghq",
  "/usr/local/bin/ghq",
}

local ghq_bin

-- fail reports a problem the person can act on, without a stack position.
local function fail(message)
  error("ghq: " .. message, 0)
end

local function expand(path)
  local home = os.getenv("HOME")
  if home ~= nil and path:sub(1, 2) == "~/" then
    return home .. path:sub(2)
  end
  return path
end

-- ghq runs ghq and returns its result. A program that never ran, such as
-- one that is not there, is nil, and the next candidate is tried.
local function ghq(...)
  local argv = { ... }
  local function run(program)
    local command = { program }
    for _, arg in ipairs(argv) do command[#command + 1] = arg end
    return rex.exec(command)
  end
  if ghq_bin ~= nil then return run(ghq_bin) end
  for _, candidate in ipairs(GHQ) do
    local program = expand(candidate)
    local r = run(program)
    if r ~= nil then
      ghq_bin = program
      return r
    end
  end
end

-- project_paths lists the repositories in ghq's order, which sorts whole
-- paths, so the folders under one owner stay together.
local function project_paths()
  local r = ghq("list", "-p")
  if r == nil then
    fail("not found (PATH, ~/.local/share/mise/shims, ~/go/bin, "
      .. "/opt/homebrew/bin, /usr/local/bin)")
  end
  if not r.ok then fail("exited " .. tostring(r.code)) end
  local paths = {}
  for line in r.stdout:gmatch("[^\r\n]+") do
    paths[#paths + 1] = line
  end
  if #paths == 0 then fail("no repositories") end
  return paths
end

-- segments splits a path, dropping the leading empty one of an absolute
-- path.
local function segments(path)
  local out = {}
  for part in path:gmatch("[^/]+") do out[#out + 1] = part end
  return out
end

-- rel_paths shortens every path by the part all of them share, which is
-- ghq's root. That is what makes the owner visible: github.com/S1M0N38/rex
-- becomes { "github.com", "S1M0N38", "rex" }. A lone repository shares its
-- own name with itself, so its last segment stands in for the whole.
local function rel_paths(paths)
  local split = {}
  for i, path in ipairs(paths) do split[i] = segments(path) end
  local common = #split[1]
  for i = 2, #split do
    local n = 0
    while n < common and n < #split[i] and split[1][n + 1] == split[i][n + 1] do
      n = n + 1
    end
    common = n
  end
  local out = {}
  for i, segs in ipairs(split) do
    local rel = {}
    for j = common + 1, #segs do rel[#rel + 1] = segs[j] end
    if #rel == 0 then rel = { segs[#segs] } end
    out[i] = rel
  end
  return out
end

-- name_rows labels each project after its folder. Two projects can share a
-- folder name, as mini.nvim does: the owner separates them, and the whole
-- path separates whatever is left, however unlikely.
local function name_rows(rows)
  local by_folder, by_owner = {}, {}
  for _, row in ipairs(rows) do
    local folder = row.rel[#row.rel]
    by_folder[folder] = (by_folder[folder] or 0) + 1
  end
  for _, row in ipairs(rows) do
    local n = #row.rel
    row.label = row.rel[n]
    if by_folder[row.label] > 1 and n >= 2 then
      row.label = row.rel[n - 1] .. "/" .. row.label
    end
    by_owner[row.label] = (by_owner[row.label] or 0) + 1
  end
  for _, row in ipairs(rows) do
    if by_owner[row.label] > 1 then row.label = table.concat(row.rel, "/") end
  end
end

-- rows describe the projects: what the picker shows, and the label of the
-- session that holds each one.
local function rows_from(paths)
  local rels = rel_paths(paths)
  local rows = {}
  for i, path in ipairs(paths) do
    local rel = rels[i]
    rows[i] = {
      id       = path,
      rel      = rel,
      title    = rel[#rel],
      subtitle = #rel > 1 and table.concat(rel, "/", 1, #rel - 1) or nil,
    }
  end
  name_rows(rows)
  return rows
end

-- sessions maps a label to the session that carries it. Labels are not
-- unique in Rex; the first one wins, which is the oldest.
local function sessions()
  local listed, err = rex.call("session.list")
  if listed == nil then error(err, 0) end
  local by_label = {}
  for _, session in ipairs(listed.sessions or {}) do
    if by_label[session.label] == nil then
      by_label[session.label] = session.session_id
    end
  end
  return by_label
end

-- show asks the app to switch to a session. One on this server is selected
-- by queueing the client's own action. One on another server is not: the app
-- looks it up on the server that asked, and says it is not there. That
-- server is asked instead, so its apps resolve the session where it lives.
local function show(session_id, elsewhere)
  if not elsewhere then
    local asked, why = pcall(rex.client.queue, "session.select",
      { session_id = session_id })
    if not asked then
      rex.log("warn", "ghq_open: could not switch to the session: "
        .. tostring(why))
    end
    return
  end
  local listed, lerr = rex.call("client.list")
  if listed == nil then
    rex.log("warn", "ghq_open: could not switch to the session: "
      .. tostring(lerr))
    return
  end
  for _, client in ipairs(listed.clients or {}) do
    if (client.info or {}).kind == "app" then
      local _, err = rex.call("client.perform", {
        client_id  = client.client_id,
        action     = "session.select",
        args       = { session_id = session_id },
        timeout_ms = 2000,
      })
      if err ~= nil then
        rex.log("warn", "ghq_open: could not switch to the session: "
          .. tostring(err))
      end
    end
  end
end

local function run(ctx, args)
  args = args or {}
  -- Projects come from the server that holds the pane: ghq and the projects
  -- are there, while this action, rex.exec and the picker are here. rex.call
  -- already goes there, and the run it starts that way has no ctx.server of
  -- its own, so it lists its own projects rather than asking again.
  local elsewhere = ctx ~= nil and ctx.server ~= nil
  local paths
  if elsewhere then
    -- client.action answers with the action's result under result, beside the
    -- client actions it queued, which may be empty.
    local answer, err = rex.call("client.action", {
      action = "ghq_open",
      args   = { list = true },
    })
    if err ~= nil then error(err, 0) end
    if args.list then return answer and answer.result end
    paths = answer and answer.result and answer.result.paths
    if paths == nil then
      fail("no projects were listed on " .. tostring(ctx.server))
    end
  else
    local listed = project_paths()
    if args.list then return { paths = listed } end
    paths = listed
  end

  local rows = rows_from(paths)
  local open = sessions()
  local items, label_of = {}, {}
  for _, row in ipairs(rows) do
    label_of[row.id] = row.label
    items[#items + 1] = {
      id       = row.id,
      title    = row.title,
      subtitle = row.subtitle,
      icon     = "folder",
      detail   = open[row.label] ~= nil and "running" or nil,
    }
  end

  local path, why = rex.ui.pick{
    title       = "Open project",
    placeholder = "Filter projects",
    items       = items,
  }
  if path == nil then
    if why ~= "cancelled" and why ~= "unsupported" then
      rex.log("warn", "ghq_open: " .. tostring(why))
    end
    return
  end

  local label = label_of[path]
  if open[label] ~= nil then
    show(open[label], elsewhere)
    return { session_id = open[label], reused = true }
  end

  -- Creating a session does not show it, so the app is asked to switch.
  local created, err = rex.call("session.create", {
    label = label,
    initial_windows = { {
      window_label = "shell",
      layout = rex.layout.block{
        flavor  = SHELL,
        options = { cwd = path },
      },
    } },
  })
  if created == nil then error(err, 0) end
  show(created.session_id, elsewhere)
  return { session_id = created.session_id, reused = false }
end

rex.action{
  name        = "ghq_open",
  title       = "Open Project…",
  description = "Pick a repository ghq manages and go to its session, or start one in that folder",
  category    = "Projects",
  keywords    = "ghq project repo repository folder switch cd",
  -- list returns the paths instead of asking, for a server that a client on
  -- another machine asks for the projects it holds.
  args        = { list = "boolean?" },
  run         = run,
}

rex.bind("alt+cmd+p", "ghq_open")
