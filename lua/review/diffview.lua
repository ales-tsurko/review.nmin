local api = vim.api
local session = require("review.session")
local render = require("review.render")

local state = session.state

local M = {}

function M.diffview_view()
  local ok, lib = pcall(require, "diffview.lib")

  if not ok then
    return
  end

  local view = lib.get_current_view()

  if view and view.files and view.set_file_by_path and view.tabpage
    and api.nvim_tabpage_is_valid(view.tabpage) then
    return view
  end
end

function M.diffview_has_file(diffview, path)
  if not diffview or not diffview.files then
    return
  end

  for _, file in diffview.files:iter() do
    if file.path == path then
      return file
    end
  end
end

function M.diffview_window(root, file, side)
  local symbol = side == "old" and "a" or "b"

  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local diff = state.diffs[win]

    if diff and diff.toplevel == root and diff.path == file and diff.symbol == symbol then
      return win, diff
    end
  end
end

function M.load_file(path)
  local buf = vim.fn.bufnr(path)

  if buf == -1 then
    buf = vim.fn.bufadd(path)
  end

  vim.fn.bufload(buf)

  if vim.bo[buf].filetype == "" then
    api.nvim_buf_call(buf, function()
      vim.cmd("filetype detect")
    end)
  end

  return buf
end

function M.show_file(win, path)
  local buf = M.load_file(path)
  api.nvim_win_set_buf(win, buf)
  return buf
end

function M.diffview_loaded(win)
  local buf = api.nvim_win_get_buf(win)

  return api.nvim_buf_is_loaded(buf)
    and (vim.bo[buf].filetype ~= "" or api.nvim_buf_line_count(buf) > 1)
end

function M.activate_diffview(target, unfold)
  local win = M.diffview_window(target.root, target.file, target.side)

  if not win or not M.diffview_loaded(win) then
    return false
  end

  local buf = api.nvim_win_get_buf(win)
  local line = math.min(target.line or 1, api.nvim_buf_line_count(buf))
  api.nvim_win_set_cursor(win, { math.max(1, line), 0 })

  if unfold then
    state.expanded[target.thread_id] = true
  end

  state.active = { buf = buf, thread_id = target.thread_id, message_id = target.message_id }
  render.refresh()

  return true
end

function M.diffview_ready(diffview, target, unfold)
  if diffview.set_file_in_flight and diffview:set_file_in_flight() then
    return false
  end

  return M.activate_diffview(target, unfold)
end

function M.schedule_diffview_activation(diffview, target, on_activate, unfold)
  state.preview_token = state.preview_token + 1
  local token = state.preview_token

  if not M.diffview_window(target.root, target.file, target.side) then
    diffview:set_file_by_path(target.file, false, true)
  end

  local attempts = 0
  local function poll()
    if token ~= state.preview_token then
      return
    end

    if M.diffview_ready(diffview, target, unfold) then
      if on_activate then
        on_activate()
      end

      return
    end

    attempts = attempts + 1

    if attempts < 50 then
      vim.defer_fn(poll, 100)
    end
  end

  vim.defer_fn(poll, 50)
end

function M.preview_diffview(target)
  local diffview = M.diffview_view()

  if not diffview or not M.diffview_has_file(diffview, target.file) then
    return
  end

  if not M.diffview_ready(diffview, target, true) then
    M.schedule_diffview_activation(diffview, target, nil, true)
  end

  return true
end

return M
