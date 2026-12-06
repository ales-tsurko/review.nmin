local api = vim.api

local M = {}

-- Runtime state shared by the plugin modules.
M.state = {
  marks = api.nvim_create_namespace("nmin_review"),
  diffs = {}, -- Diffview+ pane data per window
  visible = true,
  active = nil, -- { buf, thread_id, message_id }
  drawn = {}, -- last rendered threads per buffer
  expanded = {}, -- folded threads opened by ReviewToggleFold
  preview_token = 0,
  cli = nil,
}

local state = M.state

-- Run git in a directory and drop the trailing newline.
function M.git(directory, ...)
  local result = vim.system({ "git", "-C", directory, ... }, { text = true }):wait()

  if result.code == 0 then
    return result.stdout:gsub("\n$", "")
  end
end

-- Find the right-hand pane of a Diffview+ tab.
function M.right_pane(root)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local diff = state.diffs[win]

    if diff and diff.symbol == "b" and diff.toplevel == root and diff.bufnr == api.nvim_win_get_buf(win) then
      return diff.rev
    end
  end
end

-- Map a Diffview+ pane to the review target and side it shows.
function M.diff_anchor(diff)
  local rev = diff.rev

  if rev.type == "LOCAL" then
    return "draft", "new"
  end

  if rev.type == "STAGE" and rev.stage == 0 then
    return "draft", "index"
  end

  if rev.type ~= "COMMIT" then
    return
  end

  if diff.symbol == "a" then
    local right = M.right_pane(diff.toplevel)

    if right and right.type == "COMMIT"
      and rev.commit == M.git(diff.toplevel, "rev-parse", "--verify", right.commit .. "^") then
      return right.commit, "old"
    end

    if right and (right.type == "LOCAL" or right.type == "STAGE")
      and rev.commit == M.git(diff.toplevel, "rev-parse", "--verify", "HEAD") then
      return "draft", "old"
    end
  end

  return rev.commit, "new"
end

-- Resolve an ordinary file buffer to a worktree-relative review target.
function M.file_context(buf)
  local name = api.nvim_buf_get_name(buf)

  if name == "" or vim.bo[buf].buftype ~= "" or name:find("://", 1, true) then
    return
  end

  local path = vim.uv.fs_realpath(name)
  local root = path and M.git(vim.fs.dirname(path), "rev-parse", "--show-toplevel")
  local file = root and vim.fs.relpath(root, path)

  if file then
    return { root = root, file = file, side = "new", target = "draft" }
  end
end

-- Resolve any buffer to its review target, preferring Diffview+ pane data.
function M.context(buf, win)
  local diff = state.diffs[win or api.nvim_get_current_win()]

  if not diff or diff.bufnr ~= buf then
    return M.file_context(buf)
  end

  if api.nvim_buf_get_name(buf) == "diffview://null" then
    return
  end

  local target, side = M.diff_anchor(diff)

  if target then
    return { root = diff.toplevel, file = diff.path, side = side, target = target, diff = true }
  end
end

-- Run nmin-review in the worktree and report failures in the editor.
function M.review_command(ctx, args, body, env)
  local result = vim.system(vim.list_extend({ state.cli }, args), {
    cwd = ctx.root,
    stdin = body,
    env = env,
    text = true,
  }):wait()

  if result.code ~= 0 then
    vim.notify(vim.trim(result.stderr), vim.log.levels.ERROR)
    return
  end

  return result.stdout
end

-- Fetch the threads for a review context.
function M.threads(ctx)
  local result = M.review_command(ctx, { "list", ctx.target })

  return result and vim.json.decode(result)
end

-- Read the selected buffer lines, or nil when the range is out of bounds.
function M.snapshot(buf, first, last)
  if first < 1 or last > api.nvim_buf_line_count(buf) then
    return
  end

  return table.concat(api.nvim_buf_get_lines(buf, first - 1, last, false), "\n")
end

-- Whether a thread belongs to the context and fits in its buffer.
function M.in_buffer(ctx, buf, thread)
  local same_side = thread.side == ctx.side
    or (ctx.target == "draft" and thread.side ~= "old" and ctx.side ~= "old")

  return thread.file == ctx.file and same_side
    and thread.first >= 1 and thread.last <= api.nvim_buf_line_count(buf)
end

-- A thread is anchored while its saved snapshot still matches the code.
function M.anchored(ctx, buf, thread)
  return M.in_buffer(ctx, buf, thread)
    and M.snapshot(buf, thread.first, thread.last) == thread.snapshot
end

function M.thread_message(thread, id)
  for _, message in ipairs(thread.messages) do
    if message.id == id then
      return message
    end
  end
end

return M
