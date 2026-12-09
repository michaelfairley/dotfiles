-- Clear the terminal and its scrollback, like Cmd+K in other terminals.
rex.bind("cmd+k", "com.superlogical.terminal.clear")
-- The session picker that Rex binds to Cmd+K by default.
rex.bind("cmd+shift+k", "session.switch")

-- A new session that asks for a name in the command palette, then runs
-- `claude -w NAME` there and names the session NAME.
local claude_session_fallback_dir = os.getenv("HOME") .. "/p/dekudeals"

-- The working directory of the focused pane's foreground program (or its
-- shell), or nil when it isn't a terminal or has none.
local function focused_dir(ctx)
  if ctx.block_id == nil then return nil end
  local p = rex.block.call("com.superlogical.terminal", "process",
    { block_id = ctx.block_id })
  if p == nil then return nil end
  if p.foreground and p.foreground.cwd then return p.foreground.cwd end
  for _, proc in ipairs(p.ancestors or {}) do
    if proc.cwd then return proc.cwd end
  end
  return nil
end

-- The root of the git repository containing dir, or dir itself when it isn't
-- in one. From a linked worktree (such as a Claude one under
-- .claude/worktrees/), this is the main repository's root: the common git dir
-- is the main repo's .git. A submodule's common dir is under its
-- superproject's .git/modules/, so that case falls back to --show-toplevel.
local function git_root(dir)
  local r = rex.exec({ "git", "rev-parse", "--path-format=absolute",
    "--git-common-dir", "--show-toplevel" }, { cwd = dir, timeout = 5 })
  if r == nil or not r.ok then return dir end
  local common, toplevel = r.stdout:match("^([^\n]+)\n([^\n]+)")
  if common == nil then return dir end
  return common:match("^(.+)/%.git$") or toplevel
end

-- s as a worktree name: lowercase, apostrophes dropped, each run of other
-- characters that aren't ASCII letters or digits turned into one hyphen, and
-- none at either end. "Don't break Login!" becomes "dont-break-login".
-- claude -w rejects names with spaces, and the result is also safe to type
-- unquoted at a shell prompt.
local function kebab(s)
  return (s:lower():gsub("'", ""):gsub("\226\128\153", ""):gsub("[^%w]+", "-")
    :gsub("^%-+", ""):gsub("%-+$", ""))
end

rex.action{
  name  = "claude_worktree_session",
  title = "New Claude Worktree Session",
  description = "Open a session at the git root (the main repo's, from a worktree) of the focused pane's directory and run claude -w with a name you type.",
  keywords = "claude worktree session",
  args  = { name = "string?" },
  run   = function(ctx, args)
    local dir = git_root(focused_dir(ctx) or claude_session_fallback_dir)
    local name = args.name
    if name == nil then
      local why
      name, why = rex.ui.input{
        title       = "Name",
        placeholder = "e.g. fix-login",
        confirm     = "Start Claude in " .. dir,
      }
      if name == nil then
        if why ~= "cancelled" then
          rex.log("warn", "claude_worktree_session: no name (" .. why .. ")")
        end
        return
      end
    end
    name = kebab(name)
    if name == "" then return end
    local s, err = rex.call("session.create", {
      label = name,
      initial_windows = { {
        layout = rex.layout.block{
          flavor  = "com.superlogical.terminal.shell",
          options = {
            cwd = dir,
            initial_input = "claude -w " .. name .. "\n",
          },
        },
      } },
    })
    if err ~= nil then error(err, 0) end
    if ctx.client_id ~= nil then
      -- Switch the app to the new session with client.perform, not
      -- rex.client.queue: queued actions run in the app only after run
      -- returns, and over a remote connection the app's session.select then
      -- failed (after a refresh, it waited a few seconds and gave up).
      -- client.perform goes through the server and reports failure, so
      -- retry briefly in case the app hasn't heard about the session yet.
      -- rex.sleep doesn't exist in config actions; running sleep(1) waits
      -- without holding up the server.
      local err
      for try = 1, 10 do
        local r
        r, err = rex.call("client.perform", {
          client_id = ctx.client_id,
          action    = "session.select",
          args      = { session_id = s.session_id },
        })
        if r ~= nil then
          if try > 1 then
            rex.log("info", "claude_worktree_session: selected on try " .. try)
          end
          err = nil
          break
        end
        rex.exec({ "sleep", "0.3" }, { timeout = 2 })
      end
      if err ~= nil then
        rex.log("warn", "claude_worktree_session: selecting " .. s.session_id
          .. " failed: " .. tostring(err))
      end
    end
    return { session_id = s.session_id, cwd = dir }
  end,
}
rex.bind("shift+cmd+h", "claude_worktree_session")
