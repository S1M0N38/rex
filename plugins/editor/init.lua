-- Neovim at the right edge of the window you are in: alt+n opens it there,
-- alt+n again detaches it (it keeps running with its buffers), and alt+n in
-- another window brings the same one over.
--
-- One editor per session, found by its label, so a pane you labelled "editor"
-- by hand is adopted too. A new pane is full height because it splits the
-- window's root split; a returning one gets the rightmost block's height,
-- because move_block anchors on a block. Best effort, accepted.

local SHELL = "com.superlogical.terminal.shell"
local TERMINAL = "com.superlogical.terminal"
local LABEL = "editor"
local WIDTH = 0.33 -- the editor's share; `ratio` counts the before part
local HOME = os.getenv("HOME")

-- $EDITOR is a shell string, so split it into the argv a terminal takes. The
-- server does not export NVIM_APPNAME, hence the fallback that carries it.
local EDITOR = (function()
  local argv = {}
  for word in (os.getenv("EDITOR") or ""):gmatch("%S+") do
    argv[#argv + 1] = word
  end
  if #argv > 0 then return argv end
  return { "env", "NVIM_APPNAME=" .. (os.getenv("NVIM_APPNAME") or "nvim-minimax"), "nvim" }
end)()

local function window_by_id(view, window_id)
  for _, w in ipairs(view.windows or {}) do
    if w.window_id == window_id then return w end
  end
end

-- The window holding the action's block, else the session's active window.
local function target_window(view, blocks, ctx)
  local me = ctx.block_id and blocks[ctx.block_id]
  return (me and window_by_id(view, me.window_id))
    or window_by_id(view, view.active_window_id)
end

local function tiled_layer(window)
  for _, l in ipairs(window.layers or {}) do
    if l.kind == "tiled" then return l end
  end
end

-- The root split, or the only block of a window that has no split yet.
local function root_anchor(layer)
  local node = layer and layer.layout
  if node == nil then return nil end
  if node.split ~= nil then return node.split.split_id end
  return node.block_id
end

-- Rightmost block, tallest first: place() anchors on a block, so this is the
-- block whose height a returning editor can share.
local function rightmost_block(layer)
  local best_x, best_h, best_id
  local walk
  walk = function(node)
    if node == nil then return end
    if node.block_id ~= nil then
      local rect = node.rect or {}
      local x, h = rect[1] or 0, rect[4] or 0
      if best_id == nil or x > best_x or (x == best_x and h > best_h) then
        best_x, best_h, best_id = x, h, node.block_id
      end
      return
    end
    if node.split ~= nil then
      walk(node.split.before)
      walk(node.split.after)
    end
  end
  walk(layer and layer.layout)
  return best_id
end

-- Prefer the directory the shell reported, then the foreground process's.
local function pane_dir(block_id)
  local r = rex.block.call(TERMINAL, "pwd", { block_id = block_id })
  local dir = r and r.pwd
  if dir ~= nil then
    dir = dir:gsub("^file://[^/]*", "") -- a pane on another host
    if dir:sub(1, 1) == "/" then return dir end
  end
  local p = rex.block.call(TERMINAL, "process", { block_id = block_id })
  local fg = p and p.foreground
  if fg ~= nil and fg.cwd ~= nil and fg.cwd ~= "" then return fg.cwd end
end

local function place(block_id, window)
  local anchor = rightmost_block(tiled_layer(window))
  if anchor == nil then error("editor: the window has no pane to place beside", 0) end
  local _, err = rex.session.move_block{
    block_id = block_id,
    anchor_block_id = anchor,
    direction = "horizontal",
    side = "after",
    ratio = 1 - WIDTH,
  }
  if err ~= nil then error(err, 0) end
  rex.session.focus_block{ block_id = block_id }
end

rex.action{
  name = "editor_toggle",
  title = "Editor",
  run = function(ctx)
    local view, err = rex.session.view{}
    if view == nil then error(err, 0) end
    local listed, lerr = rex.session.list_blocks{}
    if listed == nil then error(lerr, 0) end

    local blocks = {}
    for _, b in ipairs(listed.blocks or {}) do
      blocks[b.block_id] = b
    end

    local window = target_window(view, blocks, ctx)
    if window == nil then error("editor: no window", 0) end

    -- One editor per session, so every window finds the same one.
    local editor
    for _, b in ipairs(listed.blocks or {}) do
      if b.label == LABEL then
        editor = b
        break
      end
    end

    if editor ~= nil and editor.window_id == window.window_id then
      local _, derr = rex.session.detach_block{ block_id = editor.block_id }
      if derr ~= nil then error(derr, 0) end
      return { detached = editor.block_id }
    end

    if editor ~= nil then
      place(editor.block_id, window)
      return { block_id = editor.block_id }
    end

    local anchor = root_anchor(tiled_layer(window))
    if anchor == nil then error("editor: the window has no pane", 0) end
    -- ctx.block_id can name a pane of another session, as when run from the CLI.
    local source = (ctx.block_id and blocks[ctx.block_id] and ctx.block_id)
      or window.focused_block_id
    local dir = (source and pane_dir(source)) or HOME
    local created, cerr = rex.session.new_split{
      anchor_id = anchor,
      direction = "horizontal",
      side = "after",
      ratio = 1 - WIDTH,
      focus = true,
      layout = rex.layout.block{
        flavor = SHELL,
        label = LABEL,
        options = {
          cwd = dir,
          command = EDITOR,
        },
      },
    }
    if created == nil then error(cerr, 0) end
    return { block_id = created.block_ids[1] }
  end,
}

rex.bind("alt+n", "editor_toggle")
