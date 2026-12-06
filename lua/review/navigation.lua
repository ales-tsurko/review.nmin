local api = vim.api
local session = require("review.session")
local render = require("review.render")
local diffview = require("review.diffview")

local state = session.state

local M = {}

-- Review entries in the quickfix list carry their own thread and message IDs.
function M.quickfix_data()
  if vim.bo.filetype ~= "qf" then
    return
  end

  local line = api.nvim_win_get_cursor(0)[1]
  local item = vim.fn.getqflist({ items = 1 }).items[line]
  local entry = item and item.user_data

  if type(entry) == "string" then
    local ok, decoded = pcall(vim.json.decode, entry)
    entry = ok and decoded or nil
  end

  if type(entry) == "table" and entry.root and entry.thread_id then
    return entry
  end
end

function M.quickfix_review()
  local entry = M.quickfix_data()

  if not entry then
    return
  end

  local ctx = { root = entry.root, target = entry.target }
  local items = session.threads(ctx)

  if not items then
    return
  end

  for _, thread in ipairs(items) do
    if thread.id == entry.thread_id then
      return {
        ctx = ctx,
        thread = thread,
        message = session.thread_message(thread, entry.message_id),
      }
    end
  end
end

function M.file_window(buf)
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_buf(win) == buf then
      return win
    end
  end
end

function M.preview_window()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    local name = api.nvim_buf_get_name(buf)
    local filetype = vim.bo[buf].filetype

    if not state.diffs[win] and api.nvim_win_get_config(win).relative == ""
      and vim.bo[buf].buftype == "" and filetype ~= "qf" and filetype ~= "diff"
      and not name:find("^diffview://") then
      return win
    end
  end
end

-- Preview the quickfix selection in a code window without moving focus.
function M.follow_quickfix()
  local function target_window(path)
    local buf = vim.fn.bufnr(path)

    if buf ~= -1 then
      local win = M.file_window(buf)

      if win then
        return win, buf, false
      end
    end

    local win = M.preview_window()

    if not win then
      return
    end

    return win, diffview.show_file(win, path), true
  end

  local function remember(buf, thread_id, message_id)
    local previous = state.active
    state.active = { buf = buf, thread_id = thread_id, message_id = message_id }

    if previous and previous.buf ~= buf then
      local drawn = state.drawn[previous.buf]

      if drawn then
        render.draw(drawn.ctx, previous.buf, drawn.items)
      end
    end
  end

  local entry = M.quickfix_data()

  if not entry or not entry.file then
    return
  end

  if diffview.preview_diffview(entry) then
    return
  end

  local path = vim.fs.joinpath(entry.root, entry.file)

  if not vim.uv.fs_stat(path) then
    return
  end

  local win, buf, needs_refresh = target_window(path)

  if not win then
    return
  end

  local line = math.min(entry.line or 1, api.nvim_buf_line_count(buf))
  api.nvim_win_set_cursor(win, { math.max(1, line), 0 })

  local active = state.active

  if not needs_refresh and active and active.buf == buf
    and active.thread_id == entry.thread_id and active.message_id == entry.message_id then
    return
  end

  remember(buf, entry.thread_id, entry.message_id)

  if needs_refresh then
    render.refresh()
    return
  end

  local drawn = state.drawn[buf]

  if drawn then
    render.draw(drawn.ctx, buf, drawn.items)
  end
end

function M.quickfix_enter()
  local entry = M.quickfix_data()
  local diffview_view = diffview.diffview_view()

  if entry and diffview_view and diffview.diffview_has_file(diffview_view, entry.file) then
    local win = diffview.diffview_window(entry.root, entry.file, entry.side)

    if win and diffview.diffview_loaded(win) then
      diffview.activate_diffview(entry, true)
      api.nvim_set_current_win(win)
      return
    end

    diffview.schedule_diffview_activation(diffview_view, entry, function()
      local target = diffview.diffview_window(entry.root, entry.file, entry.side)

      if target then
        api.nvim_set_current_win(target)
      end
    end, true)
    return
  end

  vim.cmd("cc")
end

-- The review target for the current quickfix entry, buffer, or worktree.
function M.review_context()
  local entry = M.quickfix_data()

  if entry then
    return { root = entry.root, target = entry.target }
  end

  local ctx = session.context(api.nvim_get_current_buf())

  if ctx then
    return ctx
  end

  local root = session.git(vim.uv.cwd(), "rev-parse", "--show-toplevel")

  if root then
    return { root = root, target = "draft" }
  end
end

-- Put every comment and reply in the quickfix list.
function M.browse_threads()
  local ctx = M.review_context()

  if not ctx then
    vim.notify("Open a Git worktree to browse review comments.", vim.log.levels.WARN)
    return
  end

  session.review_command(ctx, { "prune", ctx.target })

  local items = session.threads(ctx)

  if not items then
    return
  end

  local function thread_entries(thread, view)
    if view and not diffview.diffview_has_file(view, thread.file) then
      return {}
    end

    local entries = {}
    local status = thread.resolved and " [resolved]" or ""
    local filename = vim.fs.joinpath(ctx.root, thread.file)

    for _, message in ipairs(render.message_order(thread)) do
      local prefix = message.id == thread.messages[1].id and "" or "  ↳ "
      local target = {
        root = ctx.root,
        target = ctx.target,
        file = thread.file,
        line = thread.last,
        thread_id = thread.id,
        message_id = message.id,
      }

      entries[#entries + 1] = {
        filename = filename,
        lnum = thread.last,
        text = ("%s#%d%s %s: %s"):format(prefix, thread.id, status, message.author,
          message.body:match("^[^\n]*")),
        user_data = vim.json.encode(target),
      }
    end

    return entries
  end

  local entries = {}
  local view = diffview.diffview_view()

  for _, thread in ipairs(items) do
    vim.list_extend(entries, thread_entries(thread, view))
  end

  if #entries == 0 then
    vim.notify("This review has no comments.")
    return
  end

  vim.fn.setqflist({}, " ", { title = "Review comments", items = entries })
  vim.cmd.copen()
  vim.keymap.set("n", "<CR>", M.quickfix_enter, {
    buffer = api.nvim_get_current_buf(),
    silent = true,
    nowait = true,
    desc = "Open review comment",
  })
end

-- Open threads for global navigation, ordered by file and position.
function M.review_threads(ctx)
  session.review_command(ctx, { "prune", ctx.target })

  local items = session.threads(ctx)

  if not items then
    return
  end

  local entries = {}
  local diffview_view = diffview.diffview_view()

  for _, thread in ipairs(items) do
    if not thread.resolved and thread.side ~= "old"
      and (not diffview_view or diffview.diffview_has_file(diffview_view, thread.file)) then
      local filename = vim.fs.joinpath(ctx.root, thread.file)

      if vim.uv.fs_stat(filename) then
        entries[#entries + 1] = { thread = thread, filename = filename }
      end
    end
  end

  table.sort(entries, function(a, b)
    if a.thread.file == b.thread.file then
      if a.thread.last == b.thread.last then
        return a.thread.id < b.thread.id
      end

      return a.thread.last < b.thread.last
    end

    return a.thread.file < b.thread.file
  end)

  return entries, items
end

-- Locate the thread under the cursor or the current quickfix entry.
local function current_thread(qf)
  if qf then
    return {
      file = qf.file,
      line = qf.line or api.nvim_win_get_cursor(0)[1],
      id = qf.thread_id,
    }
  end

  local ctx = session.context(api.nvim_get_current_buf())
  local active = state.active

  return {
    file = ctx and ctx.file,
    line = api.nvim_win_get_cursor(0)[1],
    id = active and active.buf == api.nvim_get_current_buf() and active.thread_id or nil,
  }
end

-- Pick the next entry by thread identity, or by file and line.
local function entry_index(entries, direction, current)
  local count = #entries

  if current.id then
    for index, entry in ipairs(entries) do
      if entry.thread.id == current.id then
        return direction > 0 and index % count + 1 or (index - 2) % count + 1
      end
    end
  end

  if direction > 0 then
    for index, entry in ipairs(entries) do
      local thread = entry.thread

      if not current.file or thread.file > current.file
        or (thread.file == current.file and thread.last > current.line) then
        return index
      end
    end

    return 1
  end

  for index = count, 1, -1 do
    local thread = entries[index].thread

    if not current.file or thread.file < current.file
      or (thread.file == current.file and thread.last < current.line) then
      return index
    end
  end

  return count
end

-- Open the entry in Diffview+ or in an ordinary file window.
local function open_entry(entry, qf, items, ctx)
  local function open_in_diffview()
    local view = diffview.diffview_view()

    if not view or not diffview.diffview_has_file(view, entry.thread.file) then
      return false
    end

    local target = {
      root = ctx.root,
      file = entry.thread.file,
      side = entry.thread.side,
      line = entry.thread.last,
      thread_id = entry.thread.id,
      message_id = entry.thread.messages[1].id,
    }

    if not diffview.activate_diffview(target) then
      diffview.schedule_diffview_activation(view, target)
    end

    return true
  end

  local function code_window()
    local win = api.nvim_get_current_win()

    if not qf then
      return win
    end

    for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
      if candidate ~= win and not state.diffs[candidate]
        and api.nvim_win_get_config(candidate).relative == ""
        and vim.bo[api.nvim_win_get_buf(candidate)].filetype ~= "qf" then
        return candidate
      end
    end

    return win
  end

  local function open_in_file()
    local win = code_window()
    api.nvim_set_current_win(win)

    if state.diffs[win] or vim.bo.filetype == "qf" then
      vim.notify("This comment is outside the current Diffview.", vim.log.levels.WARN)
      return
    end

    if api.nvim_buf_get_name(0) ~= entry.filename then
      diffview.show_file(win, entry.filename)
    elseif vim.bo.filetype == "" then
      api.nvim_buf_call(api.nvim_get_current_buf(), function()
        vim.cmd("filetype detect")
      end)
    end

    local line = math.min(entry.thread.last, api.nvim_buf_line_count(0))
    api.nvim_win_set_cursor(0, { math.max(1, line), 0 })

    local target_ctx = session.context(api.nvim_get_current_buf())

    if target_ctx then
      render.activate(target_ctx, api.nvim_get_current_buf(), items, entry.thread, entry.thread.messages[1])
    end
  end

  if not open_in_diffview() then
    open_in_file()
  end
end

-- Move to the next or previous thread across the review.
function M.goto_thread(direction)
  local qf = M.quickfix_data()
  local ctx = M.review_context()

  if not ctx then
    vim.notify("Open a Git worktree to navigate review comments.", vim.log.levels.WARN)
    return
  end

  local entries, items = M.review_threads(ctx)

  if #entries == 0 then
    vim.notify("This review has no comments.")
    return
  end

  open_entry(entries[entry_index(entries, direction, current_thread(qf))], qf, items, ctx)
end

return M
