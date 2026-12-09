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
--
-- A key-bound action runs on the app's own server, so rex.exec runs git on
-- this Mac even when the focused session is on another one; that only works
-- because both Macs keep repos at the same paths. rex.exec.session (Rex
-- Server 1.0.2+) runs it on the session's own host instead, so use it when
-- it exists. Its output is what a terminal shows, so lines may end in \r\n.
local function git_root(dir)
  local argv = { "git", "rev-parse", "--path-format=absolute",
    "--git-common-dir", "--show-toplevel" }
  local out
  if type(rex.exec) == "table" and rex.exec.session ~= nil then
    local r = rex.exec.session(argv, { cwd = dir, timeout = 5 })
    out = r and r.ok and r.output:gsub("\r", "")
  else
    local r = rex.exec(argv, { cwd = dir, timeout = 5 })
    out = r and r.ok and r.stdout
  end
  if not out then return dir end
  local common, toplevel = out:match("([^\n]+)\n([^\n]+)")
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
      -- Switch the app to the new session. session.select only finds
      -- sessions on the app's home server, so it fails ("not found on this
      -- server") when the focused session is on another host (a known Rex
      -- bug). Instead, place the new session right after the focused one
      -- and go to the next session, which works on any host.
      local list = rex.call("session.list")
      local sessions = (list and list.sessions) or {}
      for i, sess in ipairs(sessions) do
        if sess.session_id == ctx.session_id then
          local next_sess = sessions[i + 1]
          if next_sess ~= nil and next_sess.session_id == s.session_id then
            next_sess = sessions[i + 2]
          end
          -- session.move needs the connection attached to the session.
          local _, merr = rex.call("session.attach", { session_id = s.session_id })
          if merr == nil then
            _, merr = rex.call("session.move", {
              session_id        = s.session_id,
              before_session_id = next_sess and next_sess.session_id,
            })
          end
          if merr ~= nil then
            rex.log("warn", "claude_worktree_session: moving the session: " .. tostring(merr))
            break
          end
          rex.client.queue("session.next")
          break
        end
      end
    end
    return { session_id = s.session_id, cwd = dir }
  end,
}
rex.bind("shift+cmd+h", "claude_worktree_session")
