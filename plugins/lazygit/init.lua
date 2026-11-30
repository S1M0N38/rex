-- Lazygit in a float over the focused pane's repository: alt+g opens it,
-- alt+g again minimizes it, and quitting lazygit closes the pane.
--
-- The pane may run on another host, so the repository is found through the
-- pane's own directory listing. rex.exec runs here, not where the pane is.

local SHELL = "com.superlogical.terminal.shell"
local TERMINAL = "com.superlogical.terminal"
local HOME = os.getenv("HOME")
local BOUNDS = { 0.04, 0.04, 0.92, 0.92 }

local function decode_path(path)
  if path == nil or path == "" then return nil end
  path = path:gsub("^file://[^/]*", "")
  return (path:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function same_dir(a, b)
  return a ~= nil and b ~= nil and a:gsub("/+$", "") == b:gsub("/+$", "")
end

local function shorten(path)
  if HOME ~= nil and path:sub(1, #HOME) == HOME then
    return "~" .. path:sub(#HOME + 1)
  end
  return path
end

local function blocks(view)
  return coroutine.wrap(function()
    for _, w in ipairs(view and view.windows or {}) do
      for _, l in ipairs(w.layers or {}) do
        for _, b in ipairs(l.blocks or {}) do
          coroutine.yield(w, l, b)
        end
      end
    end
  end)
end

-- A key or a pane header names its block; the palette and the CLI don't.
local function target_block(view, ctx)
  if ctx.block_id ~= nil then return ctx.block_id end
  for _, w in ipairs(view and view.windows or {}) do
    if w.window_id == view.active_window_id then return w.focused_block_id end
  end
end

-- Prefer the directory the shell reported, then the foreground process's.
local function pane_dir(block_id)
  local r = rex.block.call(TERMINAL, "pwd", { block_id = block_id })
  local dir = decode_path(r and r.pwd)
  if dir ~= nil then return dir end
  local proc = rex.block.call(TERMINAL, "process", { block_id = block_id })
  local fg = proc and proc.foreground
  if fg ~= nil and fg.cwd ~= nil and fg.cwd ~= "" then return fg.cwd end
  return HOME
end

-- A .git entry marks the root: a directory in a clone, a file in a worktree.
local function repo_root(dir, block_id)
  if dir == nil or dir:sub(1, 1) ~= "/" then return nil end
  local at = dir:gsub("/+$", "")
  if at == "" then at = "/" end
  for _ = 1, 64 do
    local r = rex.block.call(TERMINAL, "list_dir",
      { block_id = block_id, path = at, files = true, prefix = "." })
    for _, entry in ipairs(r and r.entries or {}) do
      if entry.name == ".git" then return at end
    end
    if at == "/" then return nil end
    at = at:match("^(.*)/[^/]+$")
    if at == "" then at = "/" end
  end
end

-- The label alone isn't enough: two clones can share it.
local function locate(view, label, dir)
  for w, l, b in blocks(view) do
    if b.label == label and l.kind == "floating" and same_dir(pane_dir(b.block_id), dir) then
      return {
        block_id  = b.block_id,
        window_id = w.window_id,
        layer_id  = l.layer_id,
        state     = l.state or "normal",
      }
    end
  end
end

local function window_of(view, block_id)
  for w, _, b in blocks(view) do
    if b.block_id == block_id then return w.window_id end
  end
end

rex.action{
  name        = "lazygit",
  title       = "Lazygit",
  description = "Show or minimize the floating lazygit for the focused pane's repository",
  category    = "Git",
  keywords    = "lazygit git status stage commit branch stash log float toggle",
  run = function(ctx)
    local view = rex.session.view{}
    local block_id = target_block(view, ctx)
    if block_id == nil then error("lazygit: no focused pane", 0) end

    local here = pane_dir(block_id)
    local dir = repo_root(here, block_id)
    if dir == nil then
      error("lazygit: " .. shorten(here) .. " is not a git repository", 0)
    end

    local label = dir:match("([^/]+)$") or dir
    local found = locate(view, label, dir)

    if found == nil then
      local l, err = rex.session.new_layer{
        window_id = window_of(view, block_id),
        bounds = BOUNDS,
        focus = true,
        layout = rex.layout.block{
          flavor = SHELL,
          label = label,
          options = { cwd = dir, command = { "lazygit", "-p", dir } },
        },
      }
      if err ~= nil then error(err, 0) end
      return { opened = true, layer_id = l.layer_id, block_id = l.block_ids[1] }
    end

    if found.state == "minimized" or found.window_id ~= view.active_window_id then
      rex.session.set_layer_state{ layer_id = found.layer_id, state = "normal", focus = true }
      return { shown = true, block_id = found.block_id }
    end

    rex.session.set_layer_state{ layer_id = found.layer_id, state = "minimized" }
    return { minimized = true, block_id = found.block_id }
  end,
}

rex.bind("alt+g", "lazygit")
