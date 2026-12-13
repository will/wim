-- Plugin smoke tests
-- Load-only tests for UI plugins, behavioral tests where APIs are stable
local h = dofile "test/helpers.lua"
local trigger = require("lz.n").trigger_load

--
-- Behavioral tests (tests one key function that works headlessly)
--

local function explorer() return Snacks.picker.get({ source = "explorer" })[1] end

h.test("snacks: :Pick opens a picker", function()
  trigger "snacks.nvim"
  vim.cmd "Pick help"
  vim.wait(2000, function() return vim.bo.filetype == "snacks_picker_input" end, 20)
  local opened = vim.bo.filetype
  local function close()
    for _, picker in ipairs(Snacks.picker.get()) do
      -- closing one that is still searching can leave it erroring into the next test
      vim.wait(5000, function() return not picker:is_active() end, 20)
      picker:close()
    end
    h.leave_picker()
  end
  close()

  -- not a source like the others, but a function beside them
  vim.cmd "Pick resume"
  vim.wait(2000, function() return Snacks.picker.get()[1] end, 20)
  local resumed = (Snacks.picker.get()[1] or { opts = {} }).opts.source
  close()
  h.eq("snacks_picker_input", opened, "the help prompt never opened")
  h.eq("help", resumed, "resume did not bring help back")
  h.eq("n", vim.fn.mode(1), "left insert mode behind")
end)

-- mappings and dashboard buttons are strings, so a source that does not exist only shows
-- up when pressed
h.test("snacks: every :Pick in the config names a real source", function()
  trigger "snacks.nvim"
  local sources = require "snacks.picker.config.sources"
  local seen = 0
  for _, file in ipairs(vim.fn.globpath(vim.o.runtimepath, "lua/{will,plugins}/*.lua", false, true)) do
    for _, line in ipairs(vim.fn.readfile(file)) do
      local name = line:match "[:>]Pick ([%w_]+)"
      if name then
        seen = seen + 1
        h.assert(sources[name] or name == "resume", "no such picker: " .. name)
      end
    end
  end
  h.assert(seen >= 15, "only found " .. seen .. " uses, so this is not reading the config")
end)

h.test("snacks: <leader>sn opens noice's history", function()
  trigger "snacks.nvim"
  trigger "noice.nvim"
  -- noice records nothing without a UI attached, so stand in for its history
  local source = require("noice.integrations.snacks").source
  local finder, format, preview = source.finder, source.format, source.preview
  source.finder = function() return { { text = "from noice" } } end
  source.format, source.preview = "text", "none"

  vim.api.nvim_feedkeys(" sn", "x", false)
  local picker
  local found = vim.wait(3000, function()
    picker = Snacks.picker.get()[1]
    return picker and picker:count() == 1
  end, 20)
  local text = found and picker:items()[1].text
  if picker then picker:close() end
  h.leave_picker()
  source.finder, source.format, source.preview = finder, format, preview
  h.eq("from noice", text)
end)

h.test("snacks: grep has a hidden-file toggle", function()
  trigger "snacks.nvim"
  if vim.fn.executable "rg" ~= 1 then
    print "    (no rg; skipped driving the picker)"
    return
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ "needle" }, dir .. "/shown.txt")
  vim.fn.writefile({ "needle" }, dir .. "/.hidden.txt")

  local picker = Snacks.picker.grep { cwd = dir, search = "needle" }
  local function finds(n)
    return vim.wait(3000, function() return not picker:is_active() and picker:count() == n end, 20)
  end
  local ok, err = pcall(function()
    h.assert(finds(1), "expected only the visible file, got " .. picker:count())
    local map = vim.api.nvim_buf_call(
      picker.input.win.buf,
      function() return vim.fn.maparg("<M-h>", "i", false, true) end
    )
    h.assert(map.callback, "<M-h> is not bound in the prompt")
    picker:action "toggle_hidden"
    h.assert(finds(2), "the toggle did not add the hidden file, got " .. picker:count())
  end)

  picker:close()
  h.leave_picker()
  vim.fn.delete(dir, "rf")
  if not ok then error(err) end
end)

h.test("trouble: diagnostics command works", function()
  trigger "trouble.nvim"
  local trouble = require "trouble"
  -- Verify API exists and is callable
  h.assert(type(trouble.toggle) == "function", "trouble.toggle missing")
  h.assert(type(trouble.open) == "function", "trouble.open missing")
end)

-- trouble's lsp source is what broke on Nvim 0.12: it used to call the removed
-- vim.lsp.util._str_byteindex_enc and client.request in the dot form. Requiring the
-- module and driving a real view is what actually exercises that code.
h.test("trouble: lsp source loads and a view opens and closes", function()
  trigger "trouble.nvim"
  h.require_ok "trouble.sources.lsp"

  local trouble = require "trouble"
  trouble.open { mode = "diagnostics" }
  vim.wait(200, function() return false end)
  trouble.close()
  vim.wait(100, function() return false end)

  vim.cmd "Trouble qflist toggle"
  vim.wait(200, function() return false end)
  vim.cmd "Trouble qflist close"
end)

h.test("gitsigns: API available", function()
  trigger "gitsigns.nvim"
  local gitsigns = require "gitsigns"
  h.assert(type(gitsigns.stage_hunk) == "function", "gitsigns.stage_hunk missing")
  h.assert(type(gitsigns.blame_line) == "function", "gitsigns.blame_line missing")
end)

-- gitsigns 2.0 deprecated undo_stage_hunk (stage_hunk toggles staged hunks now) and
-- toggle_deleted (preview_hunk_inline supersedes it). Our mappings live in on_attach,
-- which only runs for buffers in a real repo, so drive it directly.
h.test("gitsigns: our mappings call the non-deprecated actions", function()
  trigger "gitsigns.nvim"

  -- gitsigns aborts setup outright when git is missing, so our config is never
  -- recorded: `nix flake check` builds from the store, which has no git on PATH.
  if vim.fn.executable "git" ~= 1 then
    print "    (no git; gitsigns skips setup, skipped)"
    return
  end

  local gitsigns = require "gitsigns"
  local on_attach = require("gitsigns.config").config.on_attach
  h.assert(type(on_attach) == "function", "our on_attach was not recorded")

  vim.cmd "enew"
  local buf = vim.api.nvim_get_current_buf()
  local ok, err = pcall(function()
    on_attach(buf)
    local function callback(lhs) return vim.fn.maparg(lhs, "n", false, true).callback end
    -- there is no per-hunk unstage left: stage_hunk toggles, so <leader>hs already
    -- covers it, and <leader>hU must not be a second copy of the same action
    h.eq(gitsigns.reset_buffer_index, callback "<leader>hU", "<leader>hU should reset_buffer_index")
    h.eq(gitsigns.stage_hunk, callback "<leader>hs", "<leader>hs should stage_hunk")
    h.assert(callback "<leader>hU" ~= callback "<leader>hs", "<leader>hU duplicates <leader>hs again")
    -- preview_hunk_inline clears itself on CursorMoved, so it lives in the git
    -- namespace rather than pretending to be a <leader>t toggle
    h.eq(gitsigns.preview_hunk_inline, callback "<leader>hi", "<leader>hi should preview_hunk_inline")
    h.eq(nil, callback "<leader>td", "<leader>td is back in the toggle namespace")
    h.eq(gitsigns.toggle_current_line_blame, callback "<leader>tb", "<leader>tb should be the real toggle")
    h.assert(callback "<leader>hc", "<leader>hc is not mapped")

    -- and nothing we bind may be one of the actions gitsigns has since deprecated
    local retired = { "undo_stage_hunk", "toggle_deleted", "next_hunk", "prev_hunk" }
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
      for _, name in ipairs(retired) do
        h.assert(map.callback ~= gitsigns[name], map.lhs .. " is bound to the deprecated " .. name)
      end
    end
  end)

  vim.cmd "bwipeout!"
  if not ok then error(err) end
end)

-- <leader>hU runs the only real unstage gitsigns still has. That one only rewrites
-- the index, which is what separates it from <leader>hR, so drive it against a
-- throwaway repo and check both.
h.test("gitsigns: <leader>hU unstages the index and leaves the worktree alone", function()
  trigger "gitsigns.nvim"

  if vim.fn.executable "git" ~= 1 then
    print "    (no git; gitsigns skips setup, skipped)"
    return
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local function git(...) return vim.system({ "git", "-C", dir, ... }, { text = true }):wait().stdout or "" end
  local function staged() return git("diff", "--cached", "--name-only") end
  local function until_true(fn)
    for _ = 1, 100 do
      if fn() then return true end
      vim.wait(50)
    end
    return false
  end

  git("init", "-q", "-b", "main")
  git("config", "user.email", "wim@example.com")
  git("config", "user.name", "wim")
  local file = dir .. "/hunk.txt"
  vim.fn.writefile({ "one", "two", "three" }, file)
  git("add", "hunk.txt")
  git("commit", "-qm", "init")

  vim.cmd.edit(file)
  local buf = vim.api.nvim_get_current_buf()
  local ok, err = pcall(function()
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, { "TWO" })
    vim.cmd "silent write"
    h.assert(
      until_true(function() return #(require("gitsigns").get_hunks(buf) or {}) > 0 end),
      "gitsigns never saw a hunk"
    )

    vim.api.nvim_win_set_cursor(0, { 2, 0 })

    vim.api.nvim_feedkeys(" hs", "x", false)
    h.assert(until_true(function() return staged():find "hunk.txt" ~= nil end), "<leader>hs did not stage the hunk")

    vim.api.nvim_feedkeys(" hU", "x", false)
    h.assert(
      until_true(function() return staged():find "hunk.txt" == nil end),
      "<leader>hU did not unstage: " .. staged()
    )
    h.assert(git("diff", "--name-only"):find "hunk.txt", "<leader>hU reset the worktree, not just the index")
    h.eq("TWO", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1], "<leader>hU changed the buffer")

    -- gitsigns folded show_commit into show(), whose own default is the current window
    local wins = #vim.api.nvim_tabpage_list_wins(0)
    vim.api.nvim_feedkeys(" hc", "x", false)
    h.assert(until_true(function() return vim.bo.filetype == "git" end), "<leader>hc did not show the commit")
    h.eq(wins + 1, #vim.api.nvim_tabpage_list_wins(0), "<leader>hc should open a split")
    vim.cmd "close"
  end)

  -- the directory goes when nvim exits: gitsigns may still be about to run git in it, which
  -- would fail whichever test came next
  vim.cmd "bwipeout!"
  if not ok then error(err) end
end)

h.test("treesitter-context: API available", function()
  trigger "nvim-treesitter-context"
  local ctx = require "treesitter-context"
  h.assert(type(ctx.go_to_context) == "function", "go_to_context missing")
end)

h.test("mini.surround: API available", function()
  local surround = require "mini.surround"
  h.assert(type(surround.add) == "function", "surround.add missing")
  h.assert(type(surround.delete) == "function", "surround.delete missing")
end)

h.test("mini.pairs: API available", function()
  local pairs = require "mini.pairs"
  h.assert(type(pairs.open) == "function", "pairs.open missing")
end)

h.test("snacks: the explorer reveals the current file, toggles, and quits with the last window", function()
  trigger "snacks.nvim"
  vim.cmd "tabnew test/fixtures/sample.lua"
  local tabs = #vim.api.nvim_list_tabpages()
  local main = vim.api.nvim_get_current_win()

  local ok, err = pcall(function()
    vim.cmd "Pick explorer"
    local revealed = vim.wait(5000, function()
      local item = explorer() and explorer():current()
      return item and vim.endswith(item.file, "test/fixtures/sample.lua")
    end, 20)
    h.assert(revealed, "the current file was not revealed")

    vim.cmd "Pick explorer"
    h.assert(vim.wait(2000, function() return not explorer() end, 20), "did not toggle closed")

    vim.cmd "Pick explorer"
    h.assert(vim.wait(2000, function() return explorer() end, 20), "did not reopen")
    h.settle(3)
    vim.api.nvim_set_current_win(main)
    vim.cmd "quit"
    local closed = vim.wait(2000, function() return #vim.api.nvim_list_tabpages() == tabs - 1 end, 20)
    h.assert(closed, "the explorer outlived the last window")
  end)

  if explorer() then explorer():close() end
  h.leave_picker()
  if #vim.api.nvim_list_tabpages() == tabs then vim.cmd "tabclose!" end
  if not ok then error(err) end
end)

--
-- Load-only tests (UI plugins, motion plugins, or complex setup required)
--

h.test("mini.indentscope", function() h.require_ok "mini.indentscope" end)
h.test("mini.icons", function() h.require_ok "mini.icons" end)
h.test("blink.cmp: set up with the nix built rust matcher", function()
  h.require_ok "blink.cmp"
  h.eq("super-tab", require("blink.cmp.config").keymap.preset)
  h.eq("rust", require("blink.cmp.fuzzy").implementation_type)
end)
h.test("rose-pine", function() h.require_ok "rose-pine" end)
h.test("nvim-web-devicons", function() h.require_ok "nvim-web-devicons" end)

h.test("leap.nvim: f/t motions jump, case sensitively, without deprecation warnings", function()
  trigger "leap.nvim"
  h.require_ok "leap"

  vim.cmd "tabnew"
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "alpha bravo charlie Delta" })

  local warnings = {}
  local notify = vim.notify
  vim.notify = function(msg, level, opts)
    if level == vim.log.levels.WARN then table.insert(warnings, msg) end
    return notify(msg, level, opts)
  end

  local function feed(keys)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_feedkeys(keys, "x", false)
    return vim.api.nvim_win_get_cursor(0)[2]
  end

  local ok, err = pcall(function()
    h.eq(12, feed "fc", "f should jump to the c of charlie")
    h.eq(17, feed "te", "t should stop before the e of charlie")
    -- lowercase d must not match the capital D of Delta, leaving the cursor put
    h.eq(0, feed "fd", "f should be case sensitive")
    h.eq(0, #warnings, "leap warned: " .. table.concat(warnings, " "))
  end)

  vim.notify = notify
  vim.cmd "tabclose!"
  vim.api.nvim_buf_delete(buf, { force = true })
  if not ok then error(err) end
end)
-- Visitor mode rides upstream's keys, which means gs is no longer cross-window
-- leaping: that moved to gW. The <Plug> keys only exist once leap is packadded, and
-- lz.n's `keys` list has to name every trigger or the real mappings never get set.
h.test("leap.nvim: visitor mode keys, and from-window moved to gW", function()
  trigger "leap.nvim"

  local function rhs(lhs, mode) return vim.fn.maparg(lhs, mode, false, true).rhs end
  h.eq("<Plug>(leap-visit)", rhs("gs", "n"), "gs should be visit now")
  h.eq("<Plug>(leap-visit-linewise)", rhs("gS", "n"))
  h.eq("<Plug>(leap-visit-text-object)", rhs("ar", "o"))
  h.eq("<Plug>(leap-visit-inner-text-object)", rhs("ir", "x"))
  h.eq("<Plug>(leap-visit-line)", rhs("rr", "o"))
  h.eq("<Plug>(leap-from-window)", rhs("gW", "n"))

  -- and each of those has to resolve to something leap's plugin/init.lua defined
  for mode, plugs in pairs {
    n = { "<Plug>(leap-visit)", "<Plug>(leap-visit-linewise)", "<Plug>(leap-from-window)" },
    x = { "<Plug>(leap-visit-text-object)", "<Plug>(leap-visit-inner-text-object)" },
    o = { "<Plug>(leap-visit-line)" },
  } do
    for _, plug in ipairs(plugs) do
      h.assert(not vim.tbl_isempty(vim.fn.maparg(plug, mode, false, true)), plug .. " unmapped in " .. mode)
    end
  end

  -- gw is still vim's own "format and keep the cursor" operator
  h.assert(vim.tbl_isempty(vim.fn.maparg("gw", "n", false, true)), "gw should be left to vim")
end)

-- Visits are asynchronous, which makes them awkward to drive headlessly. leap chains
-- vim.schedule hops, and each hop pushes the next keys into the typeahead, so a single
-- feedkeys with the x flag would run dry long before the jump and the leap input would
-- be eaten as plain normal mode keys. So feed only the keys that reach `visit()`, queue
-- the leap input for leap's own getcharstr, and from then on let every scheduled
-- callback run before executing what it queued: flushing early loses the ModeChanged
-- that tells leap the remote action is done, and the visit never comes back.
local function visit(keys, queued, done)
  vim.api.nvim_feedkeys(vim.keycode(keys), "x", false)
  vim.api.nvim_feedkeys(vim.keycode(queued), "n", false)
  for _ = 1, 20 do
    h.settle(8)
    if done() then return end
    vim.api.nvim_feedkeys("", "x", false)
  end
end

-- A visit followed by a yank should bring the text back: `yar w` grabs a remote word
-- and our VisitDone handler pastes it where the visit started (:h leap-visit-autopaste).
-- Run with 'clipboard' left as configured, which is the whole point: the handler has to
-- paste from '"' by name, because the register the visit reports may be '+' and reading
-- that goes out to a clipboard provider headless nvim has no terminal to answer.
h.test("leap.nvim: a remote yank is pasted back at the origin", function()
  trigger "leap.nvim"

  h.eq("", vim.o.clipboard, "this test is only meaningful with the configured clipboard")
  local register = vim.fn.getreg '"'
  vim.cmd "tabnew"
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "X one two", "alpha bravo charlie" })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })

  local ok, err = pcall(function()
    -- br picks out bravo, and s is the first of leap's default labels: a visit never
    -- autojumps, so even a single target has to be confirmed with its label
    visit("yarw", "brs", function() return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "X one two" end)
    h.eq("Xbravo  one two", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "the remote word was not pasted back")
    h.eq("alpha bravo charlie", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1], "the visited line was changed")
    h.eq("n", vim.fn.mode(1), "the visit did not end in normal mode")
  end)

  vim.cmd "tabclose!"
  vim.api.nvim_buf_delete(buf, { force = true })
  vim.fn.setreg('"', register)
  if not ok then error(err) end
end)

-- The guards, which are what stops the autopaste from clobbering the buffer on every
-- visit: only a yank pastes, only into the default register, and never from an empty
-- one (which would be a bare E353).
h.test("leap.nvim: autopaste leaves everything else alone", function()
  trigger "leap.nvim"

  h.eq("", vim.o.clipboard, "this test is only meaningful with the configured clipboard")
  local register = vim.fn.getreg '"'
  vim.cmd "tabnew"
  local buf = vim.api.nvim_get_current_buf()
  local function reset()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "X one two", "alpha bravo charlie" })
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
  end

  local ok, err = pcall(function()
    -- a remote delete fills the unnamed register just like a yank does, so only the
    -- operator tells them apart
    reset()
    visit("darw", "brs", function() return vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1] ~= "alpha bravo charlie" end)
    h.eq("X one two", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "a remote delete pasted")
    h.eq("alpha charlie", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1], "the remote delete did not happen")

    -- the remaining cases are about the register, and leap's own data is all the
    -- handler reads, so hand it the same shape visit() passes
    local function visit_done(data) vim.api.nvim_exec_autocmds("User", { pattern = "VisitDone", data = data }) end

    reset()
    vim.fn.setreg('"', "")
    visit_done { mode = "v", register = '"' }
    h.eq("X one two", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "an empty register still pasted")

    vim.fn.setreg('"', "NOPE")
    visit_done { mode = "v", register = "a" }
    h.eq("X one two", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "an explicit register still pasted")

    -- and the paths that should paste still do, so the guards above are not just
    -- switching the whole thing off. '+' is what v:register reports for a visit that
    -- named no register, and is accepted so an explicit "+yarw autopastes too.
    visit_done { mode = "v", register = '"' }
    h.eq("XNOPE one two", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "a visual mode visit did not paste")

    reset()
    visit_done { mode = "V", register = "+" }
    h.eq(
      "XNOPE one two",
      vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1],
      "a visit naming the clipboard register did not paste"
    )
  end)

  vim.cmd "tabclose!"
  vim.api.nvim_buf_delete(buf, { force = true })
  vim.fn.setreg('"', register)
  if not ok then error(err) end
end)

h.test("leap.nvim: gW leaps into another window", function()
  trigger "leap.nvim"

  vim.cmd "tabnew"
  local origin = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(origin, 0, -1, false, { "the origin line" })

  vim.cmd "vsplit"
  local target = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(0, target)
  vim.api.nvim_buf_set_lines(target, 0, -1, false, { "aaa bbb zebra ccc" })
  local target_win = vim.api.nvim_get_current_win()
  vim.cmd "wincmd p"

  local ok, err = pcall(function()
    vim.api.nvim_feedkeys("gWze", "x", false)
    h.eq(target_win, vim.api.nvim_get_current_win(), "gW did not leap into the other window")
    h.eq(8, vim.api.nvim_win_get_cursor(0)[2], "gW did not land on zebra")
  end)

  vim.cmd "tabclose!"
  vim.api.nvim_buf_delete(origin, { force = true })
  vim.api.nvim_buf_delete(target, { force = true })
  if not ok then error(err) end
end)

-- which-key defers the rest of its setup to VimEnter, which never fires headlessly,
-- so only the parts recorded by setup() itself are checkable here
h.test("which-key.nvim", function()
  trigger "which-key.nvim"
  h.require_ok "which-key"
  h.eq("modern", require("which-key.config").options.preset, "our modern preset was not recorded")
  h.assert(type(require("which-key").add) == "function", "which-key.add (v3 spec API) missing")
end)
h.test("terminal: <c-j> in insert mode is not a lazy loading stub", function()
  trigger "snacks.nvim"
  -- blink would fall back to the stub, which presses <c-j> again, and hang
  local found = vim.tbl_filter(function(map) return map.lhs == "<C-J>" end, vim.api.nvim_get_keymap "i")[1]
  h.assert(found and (found.rhs or ""):find("will.terminal", 1, true), "mapped to " .. vim.inspect(found))
end)

h.test("terminal: toggles, survives a :cd, runs vim-test's command, and closes with its shell", function()
  trigger "vim-test"
  local terminal = require "will.terminal"
  local shell, cwd = vim.o.shell, vim.fn.getcwd()
  vim.o.shell = "sh"

  local function window()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "snacks_terminal" then return win end
    end
  end
  local function await(what, cond) h.assert(vim.wait(5000, cond, 20), what) end

  local ok, err = pcall(function()
    terminal.toggle(1)
    await("did not open", window)
    local buf = vim.api.nvim_win_get_buf(window())
    terminal.toggle(1)
    await("did not hide", function() return not window() end)

    vim.cmd.cd "/"
    vim.fn["test#shell"]("echo ran-$((40 + 2))", "float")
    await("the strategy did not show the terminal", window)
    h.eq(buf, vim.api.nvim_win_get_buf(window()), "a :cd made a second terminal")
    await(
      "the command did not run",
      function() return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find "ran%-42" end
    )

    terminal.run "exit 3"
    await("a failing shell left its window behind", function() return not window() end)
    await("and its buffer", function() return not vim.api.nvim_buf_is_valid(buf) end)

    terminal.toggle(1)
    await("did not reopen", window)
    buf = vim.api.nvim_win_get_buf(window())
    terminal.toggle(1)
    await("did not hide again", function() return not window() end)
    vim.fn.chansend(vim.bo[buf].channel, "exit\r")
    await("a hidden shell's buffer outlived it", function() return not vim.api.nvim_buf_is_valid(buf) end)
  end)

  vim.o.shell = shell
  vim.cmd.cd(cwd)
  vim.cmd "stopinsert"
  if not ok then error(err) end
end)
h.test("neotest", function()
  trigger "neotest"
  h.require_ok "neotest"
end)

-- neotest pulls in nvim-nio, so run a real async task: nio is the piece that would
-- break if its coroutine plumbing regressed
h.test("nvim-nio: async task runs to completion", function()
  trigger "neotest"
  local nio = require "nio"
  local done = false
  nio.run(function()
    nio.sleep(1)
    done = true
  end)
  vim.wait(1000, function() return done end)
  h.assert(done, "nio task did not complete")
end)
h.test("other: <leader>a goes between a ruby file and its spec", function()
  local find = require("will.other").find
  h.eq("/p/spec/models/a/user_spec.rb", find "/p/app/models/a/user.rb")
  h.eq("/p/app/models/a/user.rb", find "/p/spec/models/a/user_spec.rb")
  h.eq(nil, find "/p/spec/spec_helper.rb")
  h.eq(nil, find "/p/README")

  local root = vim.fn.tempname()
  vim.cmd.edit(root .. "/app/models/user.rb")
  local from = vim.api.nvim_get_current_buf()
  vim.api.nvim_feedkeys(" a", "x", false)
  local to = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(to)
  vim.api.nvim_buf_delete(to, { force = true })
  if from ~= to then vim.api.nvim_buf_delete(from, { force = true }) end
  h.assert(vim.endswith(name, "/spec/models/user_spec.rb"), "went to " .. name)
end)
h.test("mini.tabline: lists buffers and marks the unsaved one", function()
  vim.cmd.edit "unsaved.txt"
  local buf = vim.api.nvim_get_current_buf()
  local clean = vim.api.nvim_eval_statusline(vim.fn.eval(vim.o.tabline:sub(3)), { use_tabline = true }).str
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "changed" })
  local dirty = vim.api.nvim_eval_statusline(vim.fn.eval(vim.o.tabline:sub(3)), { use_tabline = true }).str
  vim.api.nvim_buf_delete(buf, { force = true })
  h.assert(clean:find("unsaved.txt ", 1, true), "not listed: " .. clean)
  h.assert(not clean:find("unsaved.txt ●", 1, true), "marked before it changed: " .. clean)
  h.assert(dirty:find("unsaved.txt ●", 1, true), "not marked: " .. dirty)
end)
h.test("noice.nvim: notifications go through snacks, and <esc> dismisses them", function()
  trigger "noice.nvim"
  h.require_ok "noice"
  h.assert(require("noice.view.backend.snacks").is_available(), "noice cannot see the snacks notifier")

  local function shown()
    return #vim.tbl_filter(
      function(win) return vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "snacks_notif" end,
      vim.api.nvim_list_wins()
    )
  end
  Snacks.notifier.notify("from the test", "info")
  local appeared = vim.wait(2000, function() return shown() > 0 end, 20)
  vim.api.nvim_feedkeys(vim.keycode "<esc>", "x", false)
  local dismissed = vim.wait(2000, function() return shown() == 0 end, 20)
  h.assert(appeared, "the notification never showed")
  h.assert(dismissed, "<esc> left it on screen")
end)
h.test("lualine.nvim", function()
  trigger "lualine.nvim"
  h.require_ok "lualine"
end)
h.test("neorg", function()
  trigger "neorg"
  h.require_ok "neorg"
end)

-- diffview-plus has no spec of its own: the jujutsu.nvim spec packadds it and sources
-- its plugin/diffview.lua by hand. The fork kept the upstream `diffview` module name
-- and every `Diffview*` command, which is what makes the swap off the abandoned
-- sindrets repo a drop-in, so assert all of that rather than just that it loads.
h.test("diffview-plus: loads via the jujutsu.nvim spec, with its commands registered", function()
  trigger "jujutsu.nvim"
  h.require_ok "diffview"
  h.require_ok "diffview.lib"

  local commands = vim.api.nvim_get_commands {}
  for _, cmd in ipairs { "DiffviewOpen", "DiffviewFileHistory", "DiffviewClose", "DiffviewToggle" } do
    h.assert(commands[cmd], "command :" .. cmd .. " not registered")
  end
end)

-- Needs real history, so it only runs against a working copy: `nix flake check` builds
-- from the flake source in the store, which has no .git and no git on PATH.
h.test("diffview-plus: opens and closes a diff of real history", function()
  trigger "jujutsu.nvim"

  if vim.fn.isdirectory ".git" ~= 1 or vim.fn.executable "git" ~= 1 then
    print "    (no git working copy; skipped driving a diff)"
    return
  end

  -- jujutsu.nvim's "diffview" preset shells out to `DiffviewOpen <sha>^!`, so drive
  -- that exact form against this repo's own history.
  local lib = require "diffview.lib"
  local tabs_before = #vim.api.nvim_list_tabpages()
  local wins_before = #vim.api.nvim_list_wins()
  vim.cmd "DiffviewOpen HEAD^!"

  -- The view opens before its file list is fetched, so wait for the entries.
  vim.wait(20000, function()
    local ok, ready = pcall(function()
      local v = lib.get_current_view()
      return v ~= nil and v.files ~= nil and v.files:len() > 0
    end)
    return ok and ready == true
  end, 50)

  -- Let the view come to rest before closing it. Its entries load through a chain of
  -- coroutines awaiting git jobs, and pulling the windows out from under one of them is
  -- what used to spray "Invalid window id" tracebacks over whichever test ran next.
  vim.wait(1000, function() return false end)
  h.settle(4)

  -- Collect first, assert after closing, so a failure can't leave a tab behind.
  local view = lib.get_current_view()
  local file_count = view and view.files and view.files:len() or 0
  local tabs_after = #vim.api.nvim_list_tabpages()
  local panel_shown = false
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "DiffviewFiles" then panel_shown = true end
  end

  -- get_current_view() goes nil as soon as the tab is gone, well before the view's own
  -- coroutines have unwound. Settling on the window and tabpage counts instead keeps
  -- them from finishing inside the next test and raising "Invalid window id" there.
  vim.cmd "DiffviewClose"
  local function torn_down()
    return lib.get_current_view() == nil
      and #vim.api.nvim_list_tabpages() == tabs_before
      and #vim.api.nvim_list_wins() == wins_before
  end
  vim.wait(10000, torn_down, 50)
  h.settle(4)

  h.assert(view, "no diff view was created")
  h.assert(file_count > 0, "diff view listed no files for HEAD^!")
  h.eq(tabs_before + 1, tabs_after, "diff view did not open in its own tabpage")
  h.assert(panel_shown, "diffview file panel window never appeared")
  h.assert(
    torn_down(),
    string.format(
      "diff view did not tear down: view=%s tabs=%d/%d wins=%d/%d",
      tostring(lib.get_current_view()),
      #vim.api.nvim_list_tabpages(),
      tabs_before,
      #vim.api.nvim_list_wins(),
      wins_before
    )
  )
end)

-- This repo is jj-colocated and diffview tries git before jj, so only <leader>jh
-- asks for the jj adapter, and only for the duration of the command. Drive the key
-- rather than the command, and assert which adapter served the view.
h.test("diffview-plus: <leader>jh file history is served by the jj adapter", function()
  trigger "jujutsu.nvim"

  if vim.fn.isdirectory ".jj" ~= 1 or vim.fn.executable "jj" ~= 1 then
    print "    (no jj working copy; skipped driving the file history)"
    return
  end

  vim.cmd.edit "will/lua/will/options.lua"
  local buf = vim.api.nvim_get_current_buf()

  local lib = require "diffview.lib"
  local tabs_before = #vim.api.nvim_list_tabpages()
  local wins_before = #vim.api.nvim_list_wins()
  vim.api.nvim_feedkeys(" jh", "x", false)

  -- the view opens before its log entries are fetched, so wait for the panel
  vim.wait(15000, function()
    local ok, ready = pcall(function()
      local v = lib.get_current_view()
      return v ~= nil and v.panel ~= nil and v.panel:num_items() > 0
    end)
    return ok and ready == true
  end, 50)

  -- same as above: let the view's coroutines finish before the windows go away
  vim.wait(1000, function() return false end)
  h.settle(4)

  -- collect first, assert after closing, so a failure can't leave a tab behind
  local view = lib.get_current_view()
  local adapter = view and view.adapter and view.adapter.config_key
  local items = view and view.panel and view.panel:num_items() or 0
  local leaked = require("diffview.config").get_config().preferred_adapter

  vim.cmd "DiffviewClose"
  local function torn_down()
    return lib.get_current_view() == nil
      and #vim.api.nvim_list_tabpages() == tabs_before
      and #vim.api.nvim_list_wins() == wins_before
  end
  vim.wait(10000, torn_down, 50)
  h.settle(4)
  vim.api.nvim_buf_delete(buf, { force = true })

  h.assert(torn_down(), "the file history view did not tear down")
  h.assert(view, "no file history view was created")
  h.eq("jj", adapter, "the file history was not served by the jj adapter")
  h.assert(items > 0, "the file history listed no changes")
  -- jujutsu.nvim's own `DiffviewOpen <sha>^!` needs git, so the preference must not stick
  h.eq(nil, leaked, "the jj adapter preference leaked into the global config")
end)

-- Runs last, once every plugin above has been loaded and driven. vim.deprecated's
-- health report is populated by vim.deprecate() calls made during this session, so it
-- names the plugins that reached for an API Neovim has since removed. Scoped to the
-- plugins we pin to a moving branch, so an unrelated plugin can't fail this.
h.test("no deprecation warnings from branch-pinned plugins", function()
  local watched = { "snacks", "trouble", "which%-key", "nvim%-nio", "neotest" }

  -- Sentinel, so a report we failed to read can't pass as a clean one. A removal
  -- version this far out stays soft-deprecated, so it records without warning.
  vim.deprecate("wim.sentinel", "nothing", "0.99")

  vim.cmd "checkhealth vim.deprecated"
  vim.wait(3000, function() return vim.bo.filetype == "checkhealth" end)
  h.eq("checkhealth", vim.bo.filetype, "checkhealth buffer did not open")
  local report = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  vim.cmd "bwipeout!"
  h.assert(report:find("wim.sentinel", 1, true), "sentinel missing, so this report proves nothing:\n" .. report)

  -- only the frame that made the call: further up are plugins that merely opened the window
  -- or fired the event somebody else handled
  local callers = {}
  for frame in report:gmatch "stack traceback:\n%s*([^\n]+)" do
    table.insert(callers, frame)
  end
  h.assert(#callers > 0, "no callers in the report, so this proves nothing:\n" .. report)
  local called_by = table.concat(callers, "\n")

  local offenders = {}
  for _, plugin in ipairs(watched) do
    if called_by:find(plugin) then table.insert(offenders, (plugin:gsub("%%", ""))) end
  end
  h.eq(0, #offenders, "deprecated API use reported for: " .. table.concat(offenders, ", ") .. "\n" .. report)
end)
