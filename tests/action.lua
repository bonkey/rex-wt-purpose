local root = assert(arg[1])
package.path = root .. "/?/init.lua;" .. package.path
-- The scratch symlink loads the same module path documented for installations.
local registered, calls, state
local function call(name)
  calls[#calls + 1] = name
end
rex = {
  action = function(action) registered = action end,
  block = {
    call = function(creator, method)
      assert(creator == "com.superlogical.terminal" and method == "pwd")
      call("pwd")
      return { pwd = "file://localhost/checkout%20space/subdir" }
    end,
  },
  exec = function(argv, opts)
    assert(table.concat(argv, " ") == "git rev-parse --is-inside-work-tree")
    assert(opts.cwd == "/checkout space/subdir")
    call("git")
    return { ok = true, stdout = state.inside and "true\n" or "false\n" }
  end,
  exec_start = function(argv, opts)
    call("start")
    state.argv, state.opts = argv, opts
    return state.handle, "test spawn failure"
  end,
  ui = {
    input = function(prompt)
      assert(prompt.title == "Purpose or ticket URL")
      call("input")
      return state.purpose
    end,
    pick = function(picker)
      call("pick")
      state.items = picker.items
      return state.choice
    end,
  },
}
rex.exec = setmetatable({ start = rex.exec_start }, { __call = rex.exec })
-- __call receives its table before the argument list.
local exec = getmetatable(rex.exec).__call
getmetatable(rex.exec).__call = function(_, ...) return exec(...) end

local plugin = require("rex-wt-purpose")
local docs = assert(io.open(arg[2], "r"))
local binding = assert(docs:read("*a"):match('rex%.bind%("alt%+cmd%+shift%+n", "wt_purpose_create"%)'))
docs:close()
rex.bind = function(key, name)
  assert(key == "alt+cmd+shift+n" and name == registered.name)
end

local ctx = { session_id = "session:source", block_id = "block:source" }
local function run(purpose, choice, inside, args, opts, spawn_fails)
  calls = {}
  state = { purpose = purpose, choice = choice, inside = inside, handle = not spawn_fails }
  plugin.setup(opts or {})
  assert(registered.name == "wt_purpose_create" and registered.title == "Worktree from purpose")
  return pcall(registered.run, ctx, args or {})
end

assert(run("  Repair checkout  ", "1", true))
assert((loadstring or load)(binding))()
assert(table.concat(calls, ",") == "pwd,git,input,pick,start")
assert(state.opts.detach and state.opts.cwd == "/checkout space/subdir")
assert(state.opts.env.WTP_SOURCE_SESSION == "session:source")
assert(state.opts.env.WTP_SOURCE_BLOCK == "block:source")
assert(state.argv[1] == "/bin/bash" and state.argv[2]:match("/rex%-wt%-purpose/scaffold.sh$"))
assert(state.argv[3] == "Repair checkout" and state.argv[4] == "default")
assert(state.argv[5] == "claude --allow-dangerously-skip-permissions --permission-mode plan --name {{label}}")
assert(state.argv[6] == "true" and state.opts.env.WTP_BRANCH_PREFIX == false)
assert(#state.items == 5 and state.items[5].title == "shell")

assert(run("repair", "1", true, { base = "current", mode = "direct" }, {
  branch_prefix = "", offer_remove = false, slug_command = "my-slug",
  run = { { name = "Agent", command = "agent --permission-mode plan --name {{label}}" } },
}))
assert(#state.items == 1 and state.items[1].title == "Agent")
assert(state.argv[4] == "current" and state.argv[5] == "agent --name {{label}}")
assert(state.argv[6] == "false" and state.opts.env.WTP_BRANCH_PREFIX == "")
assert(state.opts.env.WTP_SLUG_COMMAND == "my-slug")

assert(run("repair", "5", true) and state.argv[5] == "")
assert(run(nil, "1", true) and table.concat(calls, ",") == "pwd,git,input")
assert(run(" \t ", "1", true) and table.concat(calls, ",") == "pwd,git,input")
assert(run("repair", nil, true) and table.concat(calls, ",") == "pwd,git,input,pick")
local ok, err = run("repair", "1", false)
assert(not ok and err:match("Git checkout") and table.concat(calls, ",") == "pwd,git")
ok, err = run("repair", "1", true, nil, nil, true)
assert(not ok and err:match("test spawn failure"))
print("PASS Lua action")
