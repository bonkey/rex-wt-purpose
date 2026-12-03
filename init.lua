local plugin = {}
local script = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")
local terminal = "com.superlogical.terminal"

local default_run = {
  { name = "claude", command = "claude --allow-dangerously-skip-permissions --permission-mode plan --name {{label}}" },
  { name = "codex", command = "codex --yolo" },
  { name = "opencode", command = "opencode --auto" },
  { name = "vibe", command = "vibe --yolo --trust" },
  { name = "shell", command = "" },
}

local function working_directory(ctx)
  if not ctx.block_id or not ctx.session_id then return nil end
  -- Rex defaults block calls to the invoking session and block.
  local result = rex.block.call(terminal, "pwd", {})
  local pwd = result and result.pwd
  if type(pwd) ~= "string" then return nil end
  if pwd:match("^file://") then
    pwd = pwd:match("^file://[^/]*(/.*)$")
    if pwd then
      pwd = pwd:gsub("%%(%x%x)", function(byte) return string.char(tonumber(byte, 16)) end)
    end
  end
  if pwd and pwd:sub(1, 1) == "/" and not pwd:find("%z") then return pwd end
end

function plugin.setup(opts)
  opts = opts or {}
  local menu = opts.run or default_run
  local commands, items = {}, {}
  for index, entry in ipairs(menu) do
    assert(type(entry.name) == "string" and entry.name ~= "" and type(entry.command) == "string",
      "Each run entry needs a name and a command")
    local id = tostring(index)
    items[index] = { id = id, title = entry.name }
    commands[id] = entry.command
  end
  assert(#items > 0, "The run menu needs at least one entry")

  rex.action{
    name = "wt_purpose_create",
    title = "Worktree from purpose",
    args = { base = "string?", mode = "string?" },
    run = function(ctx, args)
      local cwd = working_directory(ctx)
      if not cwd then error("Open a terminal in a Git checkout to create a worktree.", 0) end
      local git = rex.exec({ "git", "rev-parse", "--is-inside-work-tree" }, { cwd = cwd, timeout = 5 })
      if not git or not git.ok or not git.stdout:match("^true%s*$") then
        error("The invoking terminal is outside a Git checkout.", 0)
      end

      local purpose = rex.ui.input{ title = "Purpose or ticket URL" }
      if not purpose then return end
      purpose = purpose:match("^%s*(.-)%s*$")
      if purpose == "" then return end
      local picked = rex.ui.pick{ title = "Run in the worktree", items = items }
      local command = commands[picked]
      if command == nil then return end

      args = args or {}
      if args.mode == "direct" then command = command:gsub(" %-%-permission%-mode plan%f[%s%z]", "", 1) end
      local handle, err = rex.exec.start({
        "/bin/bash", script .. "/scaffold.sh", purpose,
        args.base == "current" and "current" or "default",
        command, tostring(opts.offer_remove ~= false),
      }, {
        cwd = cwd, detach = true, stdout = false, stderr = false,
        env = {
          WTP_BRANCH_PREFIX = opts.branch_prefix or false,
          WTP_SLUG_COMMAND = opts.slug_command or false,
          WTP_SOURCE_SESSION = ctx.session_id,
          WTP_SOURCE_BLOCK = ctx.block_id,
        },
      })
      if not handle then error("Could not start the worktree scaffold: " .. tostring(err), 0) end
    end,
  }
end

return plugin
