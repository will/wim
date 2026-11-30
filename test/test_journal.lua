-- Journal tests: the new-entry skeleton, reference linkifying, and the standup message.
--
-- These all go through a real norg buffer rather than a scratch one. Everything here
-- reads the treesitter tree, and the norg parser's queries only arrive once lz.n has
-- packadded neorg off FileType, so h.open is the only path that gets the ordering right.
local h = dofile "test/helpers.lua"

local dir = vim.fn.tempname() .. "/journal"
vim.fn.mkdir(dir, "p")

-- every norg buffer asks gh about the pull requests it mentions; only the tests of that
-- turn it back on, with gh stood in for
require("will.github").config.enabled = false

--- Write a norg file and open it the way a user would.
---@param name string
---@param lines string[]
---@return integer buf
local function open_norg(name, lines)
  local path = dir .. "/" .. name
  vim.fn.writefile(lines, path)
  h.open(path)
  h.eq("norg", vim.bo.filetype, name .. " did not become a norg buffer")
  return vim.api.nvim_get_current_buf()
end

--- Swaps in a section list for the duration of `fn`, since the defaults are the author's
--- own and a test that asserted against them would be a test of personal taste.
local function with_sections(specs, fn)
  local journal = require "will.journal"
  local sections = journal.config.sections
  journal.config.sections = specs

  local ok, err = pcall(fn)
  journal.config.sections = sections
  if not ok then error(err) end
end

--- 2022-03-24 was a Thursday, which is the whole point: the weekday is computed from the
--- date rather than written down, so a wrong one would be caught here.
---
--- Opening the file is the whole test: scaffolding hangs off the ftplugin, not off
--- `:Journal`, so that `:Neorg journal today` in a day-old session fills the entry too.
h.test("a new entry is scaffolded with its own date and the configured sections", function()
  with_sections({ { "Summary", standup = true }, "Reference" }, function()
    local name = "2022-03-24_thursday.norg"
    local buf = open_norg(name, {})
    h.eq(
      table.concat({ "2022-03-24 Thursday", "", "* Summary", "* Reference" }, "\n"),
      table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"),
      "opening the entry did not scaffold it"
    )
    -- putting a new file on disk is `:Journal`'s business, not every buffer's. ('modified'
    -- is no use here: nvim folds an edit made during the FileType into the read itself.)
    h.eq(0, #vim.fn.readfile(dir .. "/" .. name), "the scaffold was written out rather than left in the buffer")
  end)
  vim.cmd "bwipeout!"
end)

-- A Monday has to carry from the Friday before it, which neorg's week folders put in a
-- different directory, and after time off the last entry may be weeks back. So the whole
-- journal is searched rather than yesterday's filename guessed at.
h.test("a carried section brings unfinished work forward across week folders", function()
  local journal = require "will.journal"
  local notes = vim.fn.tempname()
  vim.fn.mkdir(notes .. "/journal/2022/11", "p")
  vim.fn.mkdir(notes .. "/journal/2022/12", "p")

  -- the Friday, two weeks back, with the stale entry in between that must not win
  vim.fn.writefile(
    { "2022-03-11 Friday", "", "* TODO", "   - ( ) ancient" },
    notes .. "/journal/2022/11/2022-03-11_friday.norg"
  )
  -- stylua: ignore
  vim.fn.writefile({
    "2022-03-18 Friday",
    "",
    "* TODO",
    "   - ( ) chase the review",
    "   -- ( ) and its follow-up",
    "   -- (x) a finished child, which stays behind",
    "   - (x) shipped it",
    "   - (_) dropped it",
    "   - (-) half done",
    "   some loose prose",
    "",
    "* Log",
    "   - ( ) not this section",
  }, notes .. "/journal/2022/12/2022-03-18_friday.norg")

  local saved = journal.config.notes_dir
  journal.config.notes_dir = notes

  local ok, err = pcall(function()
    with_sections({ { "TODO", carry = true }, "Log" }, function()
      -- the Monday after, in a third week folder
      local path = notes .. "/journal/2022/13/2022-03-21_monday.norg"
      vim.fn.mkdir(vim.fs.dirname(path), "p")
      vim.fn.writefile({}, path)
      h.open(path)

      -- stylua: ignore
      h.eq(table.concat({
        "2022-03-21 Monday",
        "",
        "* TODO",
        "   - ( ) chase the review",
        "   -- ( ) and its follow-up",
        "   - (-) half done",
        "   some loose prose",
        "* Log",
      }, "\n"), table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"), "wrong carry forward")
      vim.cmd "bwipeout!"
    end)
  end)

  journal.config.notes_dir = saved
  vim.fn.delete(notes, "rf")
  if not ok then error(err) end
end)

-- A carried `[widget#324]` is only a label; its URL lives in the links section, which is
-- not carried. Only the definitions the carried lines still use come across with them.
h.test("carried references bring their link definitions with them", function()
  local journal = require "will.journal"
  local notes = vim.fn.tempname()
  vim.fn.mkdir(notes .. "/journal/2022/12", "p")

  -- stylua: ignore
  vim.fn.writefile({
    "2022-03-18 Friday",
    "",
    "* TODO",
    "   - ( ) chase [widget#324] and [KEY-7]",
    "   - (x) shipped [widget#9]",
    "",
    "* Log",
    "   - looked at [Widget#324] and [other#1]",
    "",
    "* Links",
    "   [widget#324]{https://x.test/324}",
    "   [widget#9]{https://x.test/9}",
    "   [KEY-7]{https://x.test/KEY-7}",
    "   [other#1]{https://x.test/other}",
  }, notes .. "/journal/2022/12/2022-03-18_friday.norg")

  local saved = journal.config.notes_dir
  journal.config.notes_dir = notes

  local ok, err = pcall(function()
    -- the links section first, so its definitions are written before the section that
    -- wanted them has been laid out
    with_sections({ { "Links", links = true }, { "TODO", carry = true }, "Log" }, function()
      local path = notes .. "/journal/2022/12/2022-03-21_monday.norg"
      vim.fn.writefile({}, path)
      h.open(path)

      -- stylua: ignore
      h.eq(table.concat({
        "2022-03-21 Monday",
        "",
        "* Links",
        "   [widget#324]{https://x.test/324}",
        "   [KEY-7]{https://x.test/KEY-7}",
        "* TODO",
        "   - ( ) chase [widget#324] and [KEY-7]",
        "* Log",
      }, "\n"), table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"), "wrong carried links")
      vim.cmd "bwipeout!"
    end)
  end)

  journal.config.notes_dir = saved
  vim.fn.delete(notes, "rf")
  if not ok then error(err) end
end)

-- Scaffolding is for a brand new entry. Yesterday's, reopened, has to keep what is in it
-- rather than have a fresh skeleton laid over the top.
h.test("an entry that already has content is not scaffolded", function()
  local buf = open_norg("2022-03-24_written.norg", { "* Summary", "   - already here" })
  h.eq(false, require("will.journal").scaffold(buf), "an entry with content was scaffolded")
  h.eq("* Summary", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1], "the entry was overwritten")
  vim.cmd "bwipeout!"
end)

-- A norg file with no date in its name is not a journal entry, so it has no date to be
-- scaffolded with and must be left alone rather than given today's.
h.test("a dateless norg file is not scaffolded", function()
  local buf = open_norg("scratch.norg", {})
  h.eq(false, require("will.journal").scaffold(buf), "a dateless file was scaffolded")
  vim.cmd "bwipeout!"
end)

-- A bare string and a flagged table mean the same thing bar the flag, and every caller
-- reads the list through this rather than handling both shapes itself.
h.test("section shorthand and the flagged form normalise the same way", function()
  with_sections({ "Plain", { "Flagged", standup = true } }, function()
    local flat = {}
    for _, section in ipairs(require("will.journal").sections()) do
      flat[#flat + 1] = section.name .. "=" .. tostring(section.standup)
    end
    h.eq("Plain=false,Flagged=true", table.concat(flat, ","), "sections did not normalise")
  end)
end)

--- The link rules the real config reads from the notes directory, inlined so these tests
--- do not depend on a settings file being present.
local function with_links(fn)
  local journal = require "will.journal"
  local links = journal.config.links

  journal.config.links = {
    {
      pattern = "([%w][%w%._%-/]*)#(%d+)",
      url = function(repo, number)
        if not repo:find "/" then repo = "an-org/" .. repo end
        return ("https://github.com/%s/pull/%s"):format(repo, number)
      end,
    },
    { pattern = "KEY%-%d+", url = "https://tracker.example.com/browse/%s" },
  }

  local ok, err = pcall(fn)
  journal.config.links = links
  if not ok then error(err) end
end

h.test("references become norg links, and anything already linked is left alone", function()
  local buf = open_norg("2022-03-24_linkify.norg", {
    "@document.meta",
    "title: widget#999",
    "@end",
    "",
    "* Today",
    "   - Landed widget#324 and other-org/thing#12",
    "   - Ticket KEY-3279257 blocks it",
    "   - Already {https://github.com/an-org/widget/pull/7}[widget#7]",
    "   - Verbatim `widget#111`",
    "   - Not refs: XKEY-1 KEY-1x UTF-8 GPT-4",
    "",
    "   @code sh",
    "   curl example.com/widget#555",
    "   @end",
  })

  -- no section flagged to hold them, so the URL goes inline: the other form has a test of
  -- its own, and the protections below are the same either way
  with_links(function()
    with_sections({ "Today" }, function()
      h.assert(require("will.journal").linkify(buf), "linkify reported no rewrite")
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local github = "https://github.com/an-org/widget/pull/"

      h.eq("title: widget#999", lines[2], "@document.meta was rewritten")
      h.eq(
        "   - Landed {"
          .. github
          .. "324}[widget#324] and {https://github.com/other-org/thing/pull/12}[other-org/thing#12]",
        lines[6],
        "a bare reference, or an explicitly-orged one, did not linkify"
      )
      h.eq(
        "   - Ticket {https://tracker.example.com/browse/KEY-3279257}[KEY-3279257] blocks it",
        lines[7],
        "a tracker key did not linkify"
      )
      h.eq("   - Already {" .. github .. "7}[widget#7]", lines[8], "an existing link was linkified again")
      h.eq("   - Verbatim `widget#111`", lines[9], "a verbatim span was rewritten")
      h.eq("   - Not refs: XKEY-1 KEY-1x UTF-8 GPT-4", lines[10], "a false positive was linkified")
      h.eq("   curl example.com/widget#555", lines[13], "a @code block was rewritten")

      -- a second pass must be a no-op, since InsertLeave runs this over the whole buffer
      h.eq(false, require("will.journal").linkify(buf), "linkify was not idempotent")
    end)
  end)
  vim.cmd "bwipeout!"
end)

-- What `gx` opens and what `gd` follows, for each shape a link comes in. Neovim's own
-- `gx` reads the word under the cursor, so on a label it would hand `widget#325` to the
-- browser; resolving from the tree is what gets the URL, wherever it is written down.
h.test("the link under the cursor resolves to its URL, label or not", function()
  local buf = open_norg("2022-03-25_target.norg", {
    "* Log",
    "   - anchor [widget#325] here",
    "   - inline {https://x.test/324}[widget#324] here",
    "   - heading {* Log}[back to the log]",
    "   - bare https://x.test/bare here",
    "   - prose with no link at all",
    "",
    "* Links",
    "   [widget#325]{https://x.test/325}",
  })

  local journal = require "will.journal"
  local function target(row, needle)
    local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
    vim.api.nvim_win_set_cursor(0, { row, assert(line:find(needle, 1, true)) - 1 })
    return journal.target(buf)
  end

  h.eq("https://x.test/325", target(2, "widget#325"), "a declaration did not resolve to its definition")
  h.eq("https://x.test/324", target(3, "widget#324"), "an inline link's label did not resolve")
  h.eq("https://x.test/324", target(3, "https"), "an inline link's own URL did not resolve")
  h.eq("https://x.test/325", target(9, "widget#325"), "the definition itself did not resolve")

  -- nil hands the key back to what it would otherwise have done: the `<cfile>` under the
  -- cursor for gx, and neorg's hop, which jumps to headings properly, for gd
  h.eq(nil, target(4, "back to"), "a heading link should be a jump, not a URL to open")
  h.eq(nil, target(5, "https"), "a bare URL is not a link node")
  h.eq(nil, target(6, "prose"), "prose is not a link")

  vim.cmd "bwipeout!"
end)

-- With a section flagged to hold them, the URL is parked there and only the label stays
-- on the line. The standup has to put the two back together, or the Slack message would
-- lose the link that was the whole point of auto-linking.
h.test("a flagged section collects link URLs, and the standup resolves them again", function()
  local buf = open_norg("2022-03-24_anchors.norg", {
    "2022-03-24 Thursday",
    "",
    "* Log",
    "   - ( ) Landed widget#324, then widget#324 again",
    "   - ( ) Ticket KEY-7 too",
    "",
    "* Links",
  })

  local specs = { { "Log", standup = true }, { "Links", links = true } }
  with_links(function()
    with_sections(specs, function()
      local journal = require "will.journal"
      h.assert(journal.linkify(buf), "linkify reported no rewrite")

      -- stylua: ignore
      h.eq(table.concat({
        "2022-03-24 Thursday",
        "",
        "* Log",
        "   - ( ) Landed [widget#324], then [widget#324] again",
        "   - ( ) Ticket [KEY-7] too",
        "",
        "* Links",
        "   [widget#324]{https://github.com/an-org/widget/pull/324}",
        "   [KEY-7]{https://tracker.example.com/browse/KEY-7}",
      }, "\n"), table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"), "wrong anchor rewrite")

      -- a second pass must neither rewrite the labels nor define them twice
      h.eq(false, journal.linkify(buf), "linkify was not idempotent")

      h.eq(
        table.concat({
          "*2022-03-24 Thursday*",
          "",
          "*Log*",
          "• ☐ Landed [widget#324](https://github.com/an-org/widget/pull/324), then "
            .. "[widget#324](https://github.com/an-org/widget/pull/324) again",
          "• ☐ Ticket [KEY-7](https://tracker.example.com/browse/KEY-7) too",
        }, "\n"),
        require("will.standup").copy(buf),
        "the standup did not resolve the anchors"
      )
    end)
  end)
  vim.cmd "bwipeout!"
end)

-- With no settings file there are no rules, so nothing in a norg buffer is rewritten and
-- this repo carries no opinion about anybody's github org.
h.test("no configured links means no rewriting", function()
  local journal = require "will.journal"
  local links = journal.config.links
  journal.config.links = {}

  local buf = open_norg("2022-03-24_norules.norg", { "* Today", "   - Landed widget#324 and KEY-1 today" })
  local ok, err = pcall(function()
    h.eq(false, journal.linkify(buf), "something was rewritten with no rules configured")
    h.eq("   - Landed widget#324 and KEY-1 today", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1], "line changed")
  end)

  journal.config.links = links
  vim.cmd "bwipeout!"
  if not ok then error(err) end
end)

-- linkify runs on InsertLeave, with the cursor sitting just past what was typed, and the
-- link it inserts is longer than the reference it replaces.
h.test("linkify keeps the cursor on the same character", function()
  local buf = open_norg("2022-03-24_cursor.norg", { "* Today", "   - Landed widget#324 today" })
  -- the space just after the reference, found rather than counted so a reworded fixture
  -- cannot quietly move it
  local column = vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1]:find " today" - 1
  vim.api.nvim_win_set_cursor(0, { 2, column })

  with_links(function()
    require("will.journal").linkify(buf)
    local line = vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1]
    local moved = vim.api.nvim_win_get_cursor(0)[2]
    h.eq(" today", line:sub(moved + 1), "the cursor did not follow the text it was on")
  end)
  vim.cmd "bwipeout!"
end)

h.test("the standup message takes the flagged sections and drops the empty ones", function()
  -- the shape will.journal.scaffold actually writes: the date as a bare line above the
  -- first heading, and the sections themselves at level one
  local buf = open_norg("2022-03-24_standup.norg", {
    "2022-03-24 Thursday",
    "",
    "* Yesterday",
    "   - (=) Still waiting on it",
    "",
    "* Today",
    "   - ( ) Next thing",
    "   - (x) Shipped it, which belongs in the log",
    "   - (_) Dropped it",
    "",
    "* Finished",
    "   - (x) nothing here is outstanding",
    "",
    "* Blockers",
    "",
    "* Private",
    "   - not for slack",
  })

  -- "Private" is in the entry but unflagged, and "Absent" is flagged but not in the entry
  local specs = {
    { "Yesterday", standup = true },
    { "Today", standup = true },
    { "Finished", standup = true },
    { "Blockers", standup = true },
    { "Absent", standup = true },
    "Private",
  }

  with_sections(specs, function()
    local message = require("will.standup").copy(buf)
    -- stylua: ignore
    h.eq(table.concat({
      "*2022-03-24 Thursday*",
      "",
      "*Yesterday*",
      "• ⏸ Still waiting on it",
      "",
      "*Today*",
      "• ☐ Next thing",
    }, "\n"), message, "wrong standup message")
    h.assert(not message:find "log", "a done task was included")
    h.assert(not message:find "Dropped", "a cancelled task was included")
    h.assert(not message:find "Finished", "a section with only finished tasks became a bare header")
    h.assert(not message:find "Blockers", "an empty section was emitted as a bare header")
    h.assert(not message:find "Private", "an unflagged section was included")
  end)
  vim.cmd "bwipeout!"
end)

-- The date rides along with the sections rather than leading the message on its own, so
-- a scaffolded but unwritten entry still reports nothing to copy.
h.test("an entry with only its date copies nothing", function()
  local buf = open_norg("2022-03-24_untouched.norg", { "2022-03-24 Thursday", "", "* Summary", "* Log" })

  with_sections({ { "Summary", standup = true }, { "Log", standup = true } }, function()
    local notified
    local notify = vim.notify
    vim.notify = function(message) notified = message end
    local copied = require("will.standup").copy(buf)
    vim.notify = notify

    h.eq(nil, copied, "an empty entry copied something")
    h.assert(notified and notified:find "Nothing to copy", "no warning: " .. tostring(notified))
  end)
  vim.cmd "bwipeout!"
end)

h.test("the standup message translates norg markup and links for slack", function()
  local buf = open_norg("2022-03-24_markup.norg", {
    "* 2022-03-24 Thursday",
    "",
    "** Today",
    "   - (!) Kept *bold*, made /italic/ and -struck- and `code`",
    "   - ( ) Reviewed {https://github.com/an-org/widget/pull/324}[widget#324]",
    "   -- nested under it",
    "   - ( ) Bare {https://example.com} and a heading {* Today}[link]",
    "   ~ first",
    "   ~ (x) numbering skips a finished one",
    "   ~ second",
  })

  with_sections({ { "Today", standup = true } }, function()
    -- stylua: ignore
    h.eq(table.concat({
      "*Today*",
      "• ❗ Kept *bold*, made _italic_ and ~struck~ and `code`",
      "• ☐ Reviewed [widget#324](https://github.com/an-org/widget/pull/324)",
      "    ◦ nested under it",
      "• ☐ Bare https://example.com and a heading link",
      "1. first",
      "2. second",
    }, "\n"), require("will.standup").copy(buf), "wrong slack formatting")
  end)
  vim.cmd "bwipeout!"
end)

-- The settings file is what keeps an employer's org and tracker names out of this public
-- repo, so it has to actually reach both modules' config tables.
h.test("settings are read from the notes directory", function()
  local journal = require "will.journal"
  local standup = require "will.standup"
  local saved = { journal.config.notes_dir, journal.config.links, journal.config.sections, standup.config.indent }

  local notes = vim.fn.tempname()
  vim.fn.mkdir(notes .. "/journal", "p")
  journal.config.notes_dir = notes

  local ok, err = pcall(function()
    h.eq(false, journal.load_settings(), "a missing settings file was reported as applied")

    vim.fn.writefile({
      "return {",
      "  journal = {",
      "    links = { { pattern = 'ZZZ%-%d+', url = 'https://example.test/%s' } },",
      "    sections = { { 'Only This', standup = true } },",
      "  },",
      "  standup = { indent = '  ' },",
      "}",
    }, notes .. "/journal/wim.lua")

    h.assert(journal.load_settings(), "the settings file was not applied")
    h.eq(1, #journal.config.links, "the link rule did not arrive")
    h.eq("ZZZ%-%d+", journal.config.links[1].pattern, "wrong link rule")
    h.eq("  ", standup.config.indent, "settings did not reach the standup module")

    -- the defaults are a list, so a merge that spliced rather than replaced would leave
    -- the author's own sections in alongside
    local names = vim.tbl_map(function(section) return section.name end, journal.sections())
    h.eq("Only This", table.concat(names, ","), "sections were spliced instead of replaced")

    -- a typo must be reported rather than silently doing nothing
    vim.fn.writefile({ "return { journal = { linkz = {} } }" }, notes .. "/journal/wim.lua")
    local notified
    local notify = vim.notify
    vim.notify = function(message) notified = message end
    journal.load_settings()
    vim.notify = notify
    h.assert(notified and notified:find "linkz", "an unknown setting was accepted: " .. tostring(notified))
  end)

  journal.config.notes_dir, journal.config.links = saved[1], saved[2]
  journal.config.sections, standup.config.indent = saved[3], saved[4]
  vim.fn.delete(notes, "rf")
  if not ok then error(err) end
end)

h.test("journal commands and keymaps are registered", function()
  h.deferred() -- will.journal.setup runs with the rest of the deferred config

  local commands = vim.api.nvim_get_commands {}
  for _, name in ipairs { "Journal", "JournalLinkify", "JournalPRStatus" } do
    h.assert(commands[name], ":" .. name .. " is not defined")
  end

  for _, lhs in ipairs { "<leader>nj", "<leader>ny", "<leader>nt", "<leader>nn" } do
    local keys = vim.keycode(lhs)
    h.assert(vim.fn.maparg(keys, "n") ~= "", lhs .. " is not mapped")
  end
end)

-- The whole reason :Journal exists rather than :Neorg journal today. neorg creates and
-- opens the entry from inside its own command and puts nothing in it, so this is what
-- proves the skeleton lands on the buffer the command left us in and reaches disk.
h.test("the Journal command scaffolds the entry it creates", function()
  h.deferred()
  h.eq(0, #h.load { "neorg" }, "neorg failed to load")

  local modules = require "neorg.core.modules"
  local dirman = modules.get_module "core.dirman"
  h.assert(dirman, "core.dirman is not loaded")

  -- a workspace of our own: the real one is the notes the user is keeping
  local workspace = vim.fn.tempname()
  vim.fn.mkdir(workspace .. "/journal", "p")
  h.assert(dirman.add_workspace("wimtest", workspace), "could not add a test workspace")

  local config = modules.get_module_config "core.journal"
  local previous = config.workspace
  config.workspace = "wimtest"

  local ok, err = pcall(function()
    with_sections({ "Summary" }, function()
      vim.cmd "Journal"
      h.settle(3)

      local path = vim.api.nvim_buf_get_name(0)
      h.assert(path:find(os.date "%Y-%m-%d", 1, true), "Journal did not land in today's entry: " .. path)

      local expected = { os.date "%Y-%m-%d %A", "", "* Summary" }
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      h.eq(table.concat(expected, "\n"), table.concat(lines, "\n"), "wrong buffer contents")
      h.eq(false, vim.bo.modified, "the entry was left unsaved")
      h.eq(table.concat(expected, "\n"), table.concat(vim.fn.readfile(path), "\n"), "the skeleton never reached disk")
    end)
  end)

  config.workspace = previous
  pcall(vim.cmd, "bwipeout!")
  vim.fn.delete(workspace, "rf")
  if not ok then error(err) end
end)

-- lz.n re-fires FileType after it packadds neorg, so after/ftplugin/norg.lua is sourced
-- twice for the first norg buffer of the session. Both the keymap (which is `unique`) and
-- the InsertLeave autocommand would object.
h.test("the norg ftplugin attaches once per buffer", function()
  local buf = open_norg("2022-03-24_attach.norg", { "* Today" })
  h.assert(vim.b[buf].will_norg_attached, "the ftplugin did not attach")

  local failures = h.load { "neorg" } -- a no-op if already loaded, which is the point
  h.eq(0, #failures, "neorg failed to load: " .. vim.inspect(failures))

  local attached = pcall(vim.cmd.runtime, "after/ftplugin/norg.lua")
  h.assert(attached, "re-sourcing the ftplugin raised, so a second FileType would error")

  for _, lhs in ipairs { "<localleader>s", "gx", "gd" } do
    local map = vim.fn.maparg(vim.keycode(lhs), "n", false, true)
    h.assert(map.buffer == 1, lhs .. " is not buffer-local: " .. vim.inspect(map))
  end

  local autocmds = vim.api.nvim_get_autocmds { event = "InsertLeave", buffer = buf }
  h.eq(1, #autocmds, "the linkify autocommand was registered more than once")
  vim.cmd "bwipeout!"
end)

-- gd is go-to-definition from whichever LSP attached, and that map is set from LspAttach.
-- Without taking it back the norg mapping would work at first and quietly stop once a
-- client turned up. The LSP map is stood in for here rather than driven through will.lsp,
-- which needs a real client to get as far as mapping anything.
h.test("gd keeps following links after an LSP attaches", function()
  local buf = open_norg("2022-03-24_lsp.norg", { "* Today" })
  h.eq("Follow link under cursor", vim.fn.maparg("gd", "n", false, true).desc, "gd was not mapped on attach")

  vim.keymap.set("n", "gd", vim.lsp.buf.definition, { buffer = buf, desc = "Go to definition" })
  vim.api.nvim_exec_autocmds("LspAttach", { buffer = buf, data = { client_id = 1 } })
  h.settle()

  local after = vim.fn.maparg("gd", "n", false, true)
  h.eq("Follow link under cursor", after.desc, "gd stayed taken over: " .. vim.inspect(after.desc))
  vim.cmd "bwipeout!"
end)

--- A pull request as the GraphQL query returns it, open and unreviewed unless told otherwise.
local function pr(fields)
  return vim.tbl_extend("force", {
    __typename = "PullRequest",
    state = "OPEN",
    isDraft = false,
    author = { login = "someone" },
    reviewRequests = { nodes = {} },
    latestOpinionatedReviews = { nodes = {} },
    reviewThreads = { nodes = {} },
    commits = { nodes = { { commit = { statusCheckRollup = { state = "SUCCESS" } } } } },
  }, fields or {})
end

-- "Does this need me" depends on whose PR it is: on your own it is anything in the way of
-- merging, on somebody else's it is whether they asked for your review.
h.test("a pull request's status says whether it needs the viewer", function()
  local status = require("will.github").status
  local mine = { login = "me" }
  local function asked(...)
    local nodes = {}
    for _, login in ipairs { ... } do
      nodes[#nodes + 1] = { requestedReviewer = { login = login } }
    end
    return { nodes = nodes }
  end
  local function reviews(...)
    return { nodes = vim.tbl_map(function(state) return { state = state } end, { ... }) }
  end

  -- stylua: ignore
  local cases = {
    { pr { state = "MERGED" }, "merged" },
    { pr { state = "CLOSED" }, "closed" },
    { pr { isDraft = true, author = mine }, "draft" },
    { pr { author = mine, reviewDecision = "CHANGES_REQUESTED" }, "changes requested", "DiagnosticError" },
    { pr { author = mine, commits = { nodes = { { commit = { statusCheckRollup = { state = "FAILURE" } } } } } },
      "checks failing", "DiagnosticError" },
    { pr { author = mine, reviewThreads = { nodes = { { isResolved = false }, { isResolved = true } } } },
      "1 unresolved thread", "DiagnosticWarn" },
    { pr { author = mine, reviewDecision = "APPROVED" }, "approved, ready to merge", "DiagnosticOk" },
    -- a repo that requires no reviews has a null decision however the reviews went
    { pr { author = mine, latestOpinionatedReviews = reviews("COMMENTED", "APPROVED") }, "approved, ready to merge" },
    { pr { author = mine, latestOpinionatedReviews = reviews("APPROVED", "CHANGES_REQUESTED") }, "changes requested" },
    { pr { author = mine }, "no reviewers requested", "DiagnosticWarn" },
    { pr { author = mine, reviewRequests = asked("alice", "bob") }, "waiting on alice, bob", "DiagnosticInfo" },
    { pr { reviewRequests = asked("alice", "me") }, "your review requested", "DiagnosticWarn" },
    { pr { reviewDecision = "APPROVED" }, "approved", "DiagnosticOk" },
    { pr { reviewRequests = asked "alice" }, "awaiting review", "DiagnosticInfo" },
    { { __typename = "Issue", state = "OPEN" }, "open issue" },
  }
  for index, case in ipairs(cases) do
    local got = status(case[1], "me")
    h.eq(case[2], got and got.text, "case " .. index)
    if case[3] then h.eq(case[3], got.hl, "case " .. index .. " highlight") end
  end
  h.eq(nil, status(nil, "me"), "a reference gh could not resolve should have no status")
end)

h.test("github references parse from their URLs and batch into one query", function()
  local github = require "will.github"
  h.eq("an-org/widget#3", github.parse("https://github.com/an-org/widget/pull/3").key, "a pull URL did not parse")
  h.eq("an-org/widget#4", github.parse("https://github.com/An-Org/Widget/issues/4").key, "keys are not lower-cased")
  h.eq(nil, github.parse "https://github.com/an-org/widget/blob/main/x.lua", "a file URL is not a reference")
  h.eq(nil, github.parse "https://tracker.example.com/browse/KEY-1", "a tracker URL is not a reference")

  local refs = vim.tbl_map(github.parse, {
    "https://github.com/an-org/widget/pull/3",
    "https://github.com/other/thing/pull/9",
    "https://github.com/an-org/widget/pull/12",
  })
  local query, aliases = github.query(refs)
  local _, repositories = query:gsub("repository%(", "")
  h.eq(2, repositories, "references in the same repository were not batched together")
  h.eq("an-org/widget#12", aliases["r1.n12"], "an alias did not map back to its reference")
  h.eq("other/thing#9", aliases["r2.n9"], "an alias did not map back to its reference")
end)

--- Stands in for `gh api graphql`, answering from `items` (by `owner/repo#number`) the way
--- GitHub would: under the aliases the query asked for. Counts the calls it gets.
local function fake_gh(items, viewer)
  local fake = { calls = 0 }
  function fake.run(query, callback)
    fake.calls = fake.calls + 1
    local data, repo = { viewer = { login = viewer } }, nil
    for line in query:gmatch "[^\n]+" do
      local alias, owner, name = line:match '^%s*(r%d+): repository%(owner: "(.-)", name: "(.-)"%)'
      if alias then
        repo = { alias = alias, name = owner .. "/" .. name }
        data[alias] = {}
      end
      local number = line:match "^%s*n(%d+): issueOrPullRequest"
      if number then data[repo.alias]["n" .. number] = items[repo.name .. "#" .. number] end
    end
    vim.schedule(function() callback { data = data } end)
  end
  return fake
end

local function annotations(buf)
  local found = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, require("will.github").namespace, 0, -1, { details = true })) do
    found[mark[2] + 1] = table.concat(vim.tbl_map(function(chunk) return chunk[1] end, mark[4].virt_text))
  end
  return found
end

-- Declarations resolve through their definition, so `[widget#324]` on a TODO line is a
-- reference to the PR even though its URL is down in the links section.
h.test("referenced pull requests get their review status drawn beside them", function()
  local github = require "will.github"
  local saved = github.run
  github.reset()
  github.config.enabled = true

  local ok, err = pcall(function()
    local fake = fake_gh({
      ["an-org/widget#324"] = pr { author = { login = "me" }, reviewDecision = "CHANGES_REQUESTED" },
      ["an-org/widget#5"] = pr { state = "MERGED" },
    }, "me")
    github.run = fake.run

    -- opening the entry is enough: attaching fetches without being asked
    local buf = open_norg("2022-03-24_status.norg", {
      "* TODO",
      "   - ( ) chase [widget#324]",
      "   - ( ) both {https://github.com/an-org/widget/pull/5}[widget#5] and [widget#324]",
      "   - ( ) a ticket {https://tracker.example.com/browse/KEY-1}[KEY-1]",
      "",
      "* Links",
      "   [widget#324]{https://github.com/an-org/widget/pull/324}",
    })
    h.assert(vim.wait(2000, function() return annotations(buf)[2] ~= nil end), "no status was drawn")
    h.eq(1, fake.calls, "one buffer's references should take one gh call")

    local drawn = annotations(buf)
    h.eq("  ● changes requested", drawn[2], "a declaration did not get its PR's status")
    h.eq("  widget#5 ● merged  widget#324 ● changes requested", drawn[3], "a line with two PRs should label each")
    h.eq(nil, drawn[4], "a tracker link is not a PR")
    h.eq("  ● changes requested", drawn[7], "the definition did not get a status")

    github.refresh(buf)
    h.settle()
    h.eq(1, fake.calls, "a fresh status was fetched again")
    github.refresh(buf, { force = true })
    h.assert(vim.wait(2000, function() return fake.calls == 2 end), ":JournalPRStatus should refetch regardless")
    vim.cmd "bwipeout!"
  end)

  github.run = saved
  github.config.enabled = false
  github.reset()
  if not ok then error(err) end
end)

vim.fn.delete(vim.fs.dirname(dir), "rf")
