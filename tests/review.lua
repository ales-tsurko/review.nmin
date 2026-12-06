local api = vim.api
local plugin_dir = arg[1]
local diffview_dir = arg[2]
local commit = arg[3]
local path_without_cli = arg[4]

vim.opt.rtp:prepend(plugin_dir)
vim.opt.rtp:prepend(diffview_dir)
vim.cmd("filetype on")
vim.cmd("runtime plugin/diffview.lua")

require("diffview").setup {
  view = {
    default = { layout = "diff1_inline" },
    cycle_layouts = { default = { "diff1_inline", "diff2_vertical" } },
  },
}

local review = require("review")
local marks = api.nvim_get_namespaces().nmin_review

local function test_missing_sqlite()
  local original_path = vim.env.PATH
  local original_notify = vim.notify
  local error_message

  vim.env.PATH = ""
  vim.notify = function(message)
    error_message = message
  end

  review.setup()

  vim.env.PATH = original_path
  vim.notify = original_notify

  assert(error_message and error_message:find("sqlite3", 1, true))
  assert(vim.fn.exists(":ReviewComment") == 0)
end

local function wait_for(condition, description)
  assert(vim.wait(4000, condition), description)
end

local function press(keys)
  local input = api.nvim_replace_termcodes(keys, true, false, true)

  api.nvim_feedkeys(input, "xt", false)
end

local function focus_quickfix()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.bo[api.nvim_win_get_buf(win)].filetype == "qf" then
      api.nvim_set_current_win(win)
      return true
    end
  end

  return false
end

local function code_window()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.bo[api.nvim_win_get_buf(win)].filetype ~= "qf" then
      return win
    end
  end
end

local function focus_diff_pane(file, first_line)
  wait_for(function()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      local buf = api.nvim_win_get_buf(win)
      local name = api.nvim_buf_get_name(buf)
      local text = api.nvim_buf_get_lines(buf, 0, 1, false)[1]

      if name:sub(-#file) == file and text == first_line then
        api.nvim_set_current_win(win)
        return true
      end
    end
  end, "wrong diff pane for " .. file)
end

local function select_diff_file(file, first_line)
  vim.cmd.DiffviewFocusFiles()

  wait_for(function()
    return vim.fn.search("\\V" .. file, "cw") > 0
  end, "missing diff entry for " .. file)

  press("<CR>")
  focus_diff_pane(file, first_line)
end

local function save_message(command, body)
  vim.cmd(command)

  local editor = api.nvim_get_current_buf()
  assert(vim.bo.buftype == "acwrite", "expected a comment editor")
  api.nvim_buf_set_lines(editor, 0, -1, false, { body })

  vim.cmd.write()

  wait_for(function()
    return not api.nvim_buf_is_valid(editor)
  end, "comment was not saved")
end

local function virt_line_text(line)
  local parts = {}

  for _, chunk in ipairs(line) do
    parts[#parts + 1] = chunk[1]
  end

  return table.concat(parts)
end

local function virt_line_width(line)
  local width = 0

  for _, chunk in ipairs(line) do
    width = width + vim.fn.strdisplaywidth(chunk[1])
  end

  return width
end

local function expect_comment(body)
  wait_for(function()
    local extmarks = api.nvim_buf_get_extmarks(0, marks, 0, -1, { details = true })

    for _, mark in ipairs(extmarks) do
      for _, line in ipairs(mark[4].virt_lines) do
        if vim.trim(virt_line_text(line)) == body then
          assert(line[1][2] == "NminReviewComment" or line[1][2] == "NminReviewActive")
          assert(virt_line_width(line) >= api.nvim_win_get_width(0),
            "comment background should reach the right edge")
          return true
        end
      end
    end
  end, "missing inline comment: " .. body)
end

local function resolved_comment()
  for _, mark in ipairs(api.nvim_buf_get_extmarks(0, marks, 0, -1, { details = true })) do
    for _, line in ipairs(mark[4].virt_lines or {}) do
      if line[1][1]:find("%[resolved%]") then
        return true
      end
    end
  end

  return false
end

local function outdated_comment()
  for _, mark in ipairs(api.nvim_buf_get_extmarks(0, marks, 0, -1, { details = true })) do
    for _, line in ipairs(mark[4].virt_lines or {}) do
      if line[1][1]:find("%[outdated%]") then
        return true
      end
    end
  end

  return false
end

local function buffer_by_name(name)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.fs.basename(api.nvim_buf_get_name(buf)) == name then
      return buf
    end
  end
end

local function buffer_has_comment(buf, body)
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, marks, 0, -1, { details = true })) do
    for _, line in ipairs(mark[4].virt_lines or {}) do
      if vim.trim(virt_line_text(line)) == body then
        return true
      end
    end
  end

  return false
end

local function test_markdown_comment()
  local render = require("review.render")
  local thread = {
    id = 42,
    resolved = false,
    messages = {
      {
        id = 1,
        author = "Reviewer",
        body = "Use `foo` and **bar** and *baz*.\n\n```lua\nprint('x')\n```",
      },
    },
  }

  local lines = render.comment_lines(thread, 120, nil, false, false)
  local text = {}
  local highlights = {}
  local code_line

  for _, line in ipairs(lines) do
    local rendered = virt_line_text(line)

    text[#text + 1] = rendered

    for _, chunk in ipairs(line) do
      highlights[chunk[2]] = true
    end

    if rendered:find("print", 1, true) then
      code_line = line
    end
  end

  local rendered = table.concat(text, "\n")

  assert(rendered:find("Use foo and bar and baz.", 1, true), "inline markdown should render")
  assert(highlights.NminReviewCode and highlights.NminReviewStrong and highlights.NminReviewEmphasis,
    "inline markdown should keep its styles")
  assert(rendered:find("print('x')", 1, true), "fenced code should render")
  assert(not rendered:find("```", 1, true), "fence markers should be hidden")
  assert(code_line and code_line[2][2] == "NminReviewCode", "fenced code should use the code highlight")
end

local function test_working_review()
  vim.cmd.DiffviewOpen()
  select_diff_file("sample.txt", "after")

  -- The comment editor floats, so :q and Esc close it instead of quitting.
  local windows = #api.nvim_tabpage_list_wins(0)
  vim.cmd("2ReviewComment")
  local editor = api.nvim_get_current_buf()
  assert(vim.bo[editor].buftype == "acwrite", "expected a comment editor")
  assert(api.nvim_win_get_config(0).relative == "editor", "comment editor should float")
  vim.cmd("q")
  assert(not api.nvim_buf_is_valid(editor), ":q should close the comment editor")
  assert(#api.nvim_tabpage_list_wins(0) == windows, ":q should keep the other windows")

  -- Esc returns to normal mode, so :w and :q keep working.
  vim.cmd("2ReviewComment")
  editor = api.nvim_get_current_buf()
  press("ihello<Esc>")
  assert(api.nvim_buf_is_valid(editor), "Esc should not close the comment editor")
  assert(api.nvim_get_mode().mode == "n", "Esc should return to normal mode")
  vim.cmd("q!")
  assert(not api.nvim_buf_is_valid(editor), ":q! should discard the comment")

  save_message("2ReviewComment", "Unstaged comment")
  expect_comment("Unstaged comment")

  -- Comment on a staged change, then edit and reply.
  select_diff_file("staged.txt", "staged change")
  save_message("1ReviewComment", "Staged comment")
  save_message("1ReviewEdit", "Edited staged comment")
  save_message("1ReviewReply", "Staged reply")

  local select_message = vim.ui.select
  vim.ui.select = function(messages, _, callback)
    callback(messages[2])
  end
  save_message("1ReviewReply", "Nested reply")
  vim.ui.select = select_message

  local thread = api.nvim_buf_get_extmarks(0, marks, 0, -1, { details = true })[1][4]
  assert(thread.virt_lines_leftcol, "comment background should start at the pane edge")

  local rows = thread.virt_lines
  assert(vim.trim(rows[3][1][1]) == "" and vim.trim(rows[6][1][1]) == "", "messages need a blank row")
  assert(rows[4][1][1]:find("^  └─ ") and rows[7][1][1]:find("^     └─ "),
    "nested replies should be indented under their parent")

  vim.cmd("1ReviewToggleResolve")
  assert(resolved_comment(), "resolved thread should stay visible and marked")
  assert(not buffer_has_comment(api.nvim_get_current_buf(), "Staged reply"),
    "resolved thread should be folded")

  api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("doautocmd CursorMoved")
  assert(not buffer_has_comment(api.nvim_get_current_buf(), "Staged reply"),
    "normal cursor movement should not unfold")

  vim.cmd.ReviewThreads()
  press("jj")
  vim.wait(100)
  vim.cmd("doautocmd CursorMoved")
  wait_for(function()
    local buf = buffer_by_name("staged.txt")
    return buf and buffer_has_comment(buf, "Staged reply")
  end, "stepping into a reply should unfold the thread")
  vim.cmd.cclose()

  local saved = vim.system({ "nmin-review", "list" }, { text = true }):wait()
  local draft = vim.json.decode(saved.stdout)
  local messages = draft[2].messages
  assert(draft[2].resolved and messages[2].body == "Staged reply")
  assert(messages[2].parent == messages[1].id and messages[3].parent == messages[2].id)

  vim.cmd("1ReviewToggleResolve")
  saved = vim.system({ "nmin-review", "list" }, { text = true }):wait()
  draft = vim.json.decode(saved.stdout)
  assert(draft[2].resolved == false, "inline toggle should reopen the thread")
  vim.cmd.ReviewRefresh()
  save_message("2ReviewComment", "Another staged comment")

  expect_comment("Edited staged comment")
  expect_comment("Staged reply")
  expect_comment("Nested reply")
  expect_comment("Another staged comment")

  -- Moving through quickfix switches files and keeps comments visible.
  vim.cmd.ReviewThreads()
  vim.cmd("doautocmd CursorMoved")
  local expected = {
    { file = "sample.txt", comment = "Unstaged comment" },
    { file = "staged.txt", comment = "Edited staged comment" },
    { file = "staged.txt", comment = "Staged reply" },
    { file = "staged.txt", comment = "Nested reply" },
    { file = "staged.txt", comment = "Another staged comment" },
  }

  for index, entry in ipairs(expected) do
    if index > 1 then
      press("j")
      vim.wait(100)
      vim.cmd("doautocmd CursorMoved")
    end

    local buf = buffer_by_name(entry.file)
    assert(buf and buffer_has_comment(buf, entry.comment),
      "quickfix entry " .. index .. " should preview its comment")
    assert(vim.bo[buf].filetype ~= "", "quickfix entry " .. index .. " should keep filetype")
  end

  vim.cmd.cclose()

  vim.cmd.ReviewToggle()
  vim.cmd.ReviewRefresh()
  assert(#api.nvim_buf_get_extmarks(0, marks, 0, -1, {}) == 0, "hidden comments should stay hidden on refresh")

  vim.cmd.ReviewToggle()
  expect_comment("Edited staged comment")

  -- Regular file buffers never render inline comments.
  vim.cmd.DiffviewClose()
  vim.cmd.edit("sample.txt")
  assert(#api.nvim_buf_get_extmarks(0, marks, 0, -1, {}) == 0, "regular files should not render comments")
  vim.cmd.edit("staged.txt")
  assert(#api.nvim_buf_get_extmarks(0, marks, 0, -1, {}) == 0, "regular files should not render comments")

  -- Preview must keep unsaved changes in an existing buffer.
  local staged_buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(staged_buf, 0, 1, false, { "unsaved staged change" })
  assert(vim.bo[staged_buf].modified, "test buffer should be modified")

  -- Quickfix lists every message; commands target the selected reply.
  vim.cmd.ReviewThreads()
  assert(vim.fn.getqflist({ title = 0 }).title == "Review comments")
  assert(#vim.fn.getqflist() == 5, "quickfix should list every comment and reply")

  vim.cmd("doautocmd CursorMoved")
  local win = code_window()
  assert(vim.fs.basename(api.nvim_buf_get_name(api.nvim_win_get_buf(win))) == "sample.txt")
  assert(api.nvim_win_get_cursor(win)[1] == 2)
  assert(vim.bo[api.nvim_win_get_buf(win)].filetype ~= "", "preview should detect the filetype")

  press("jj")
  vim.wait(100)
  vim.cmd("doautocmd CursorMoved") -- headless input does not emit this event
  assert(vim.fs.basename(api.nvim_buf_get_name(api.nvim_win_get_buf(win))) == "staged.txt")
  save_message("ReviewEdit", "Edited reply")

  local saved = vim.system({ "nmin-review", "list" }, { text = true }):wait()
  local draft = vim.json.decode(saved.stdout)
  local edited = false

  for _, thread in ipairs(draft) do
    for _, message in ipairs(thread.messages) do
      edited = edited or message.body == "Edited reply"
    end
  end

  assert(edited, "quickfix selection should target a reply")

  -- Next and previous move between threads across files.
  vim.cmd.ReviewNextUnresolved()
  assert(vim.fs.basename(api.nvim_buf_get_name(0)) == "staged.txt")
  assert(api.nvim_win_get_cursor(0)[1] == 2)

  vim.cmd.ReviewNextUnresolved()
  assert(vim.fs.basename(api.nvim_buf_get_name(0)) == "sample.txt")

  vim.cmd.ReviewPreviousUnresolved()
  assert(vim.fs.basename(api.nvim_buf_get_name(0)) == "staged.txt")
  assert(api.nvim_win_get_cursor(0)[1] == 2)

  vim.cmd.ReviewToggleResolve()

  saved = vim.system({ "nmin-review", "list" }, { text = true }):wait()
  draft = vim.json.decode(saved.stdout)
  local staged = {}

  for _, thread in ipairs(draft) do
    if thread.file == "staged.txt" then
      staged[#staged + 1] = thread
    end
  end

  assert(#staged == 2)
  assert(staged[1].resolved == false and staged[2].resolved == true,
    "resolve should target the highlighted thread")

  -- ReviewThreads lists every message, including the resolved thread.
  vim.cmd.cclose()
  vim.cmd.ReviewThreads()
  assert(#vim.fn.getqflist() == 5, "ReviewThreads should include resolved comments")
  assert(focus_quickfix(), "quickfix window should stay open")

  -- Previous wraps past the resolved thread to the last open one.
  vim.cmd.ReviewPreviousUnresolved()
  assert(vim.fs.basename(api.nvim_buf_get_name(0)) == "staged.txt")
  assert(api.nvim_win_get_cursor(0)[1] == 1, "previous should skip a resolved thread")

  vim.cmd.ReviewNextUnresolved()
  assert(vim.fs.basename(api.nvim_buf_get_name(0)) == "sample.txt",
    "next should skip a resolved thread")

  local confirm = vim.fn.confirm
  vim.fn.confirm = function()
    return 1
  end
  vim.cmd.ReviewDelete()
  vim.fn.confirm = confirm

  saved = vim.system({ "nmin-review", "list" }, { text = true }):wait()
  draft = vim.json.decode(saved.stdout)

  for _, thread in ipairs(draft) do
    assert(thread.file ~= "sample.txt", "delete should remove the whole thread")
  end

  vim.cmd.cclose()
end

local function test_outdated_comment()
  vim.fn.writefile({ "before" }, "outdated.txt")

  local added = vim.system({ "nmin-review", "add", "draft", "outdated.txt", "new", "1", "1" },
    { stdin = "Outdated comment", text = true }):wait()
  assert(added.code == 0, added.stderr)
  vim.fn.writefile({ "after" }, "outdated.txt")

  vim.cmd.DiffviewOpen()
  select_diff_file("outdated.txt", "after")
  vim.cmd.ReviewRefresh()
  wait_for(outdated_comment, "outdated comment should be marked")
  assert(not buffer_has_comment(api.nvim_get_current_buf(), "Outdated comment"),
    "outdated thread should be folded")
  vim.cmd("1ReviewToggleFold")
  assert(buffer_has_comment(api.nvim_get_current_buf(), "Outdated comment"),
    "outdated comment should expand")
  vim.cmd.DiffviewClose()
end

local function test_commit_review()
  vim.cmd("DiffviewOpen " .. commit .. "^.." .. commit)
  select_diff_file("sample.txt", "after")
  expect_comment("Initial question")

  -- Split view puts the deleted line in the old pane.
  press("g<C-x>")
  focus_diff_pane("sample.txt", "before")
  save_message("1ReviewComment", "Old-side comment")

  local result = vim.system({ "nmin-review", "list", commit }, { text = true }):wait()
  assert(result.code == 0, result.stderr)

  local threads = vim.json.decode(result.stdout)
  assert(threads[2].side == "old" and threads[2].snapshot == "before")
end

test_missing_sqlite()

local path_with_cli = vim.env.PATH
vim.env.PATH = path_without_cli
assert(vim.fn.executable("nmin-review") == 0)
review.setup()
vim.env.PATH = path_with_cli

local normal = api.nvim_get_hl(0, { name = "Normal" })
local comment = api.nvim_get_hl(0, { name = "NminReviewComment" })
assert(comment.bg and comment.bg ~= normal.bg, "review comments should have a distinct background")

test_markdown_comment()
test_working_review()
test_outdated_comment()
test_commit_review()

print("Diffview+ review, quickfix navigation, comment backgrounds, and markdown passed")
