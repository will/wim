--- Journal entry helpers on top of neorg's `core.journal`: the skeleton a new entry
--- starts with, and shorthand references rewritten into norg links.
local M = {}

M.config = {
  --- Root of the neorg workspace, which core.dirman is also pointed at, and where the
  --- settings file described below lives.
  notes_dir = "~/notes",

  --- Format of the date a new entry opens with.
  date_format = "%Y-%m-%d %A",

  --- A heading per section, in the order a new entry lays them out. Flagging one
  --- `standup = true` is what puts it in the Slack message, which is why this list
  --- replaced neorg's template file: a template can only be copied verbatim, so its
  --- headings and the ones the standup looked for were two sets of strings with nothing
  --- keeping them in step. `carry = true` brings unfinished work forward from the last
  --- entry into a new one, and `links = true` marks the one section that collects the
  --- URLs of auto-linked references, keeping them off the lines that mention them.
  sections = {
    { "Summary", standup = true },
    { "Log", standup = true },
    "On-call",
    { "TODO", standup = true, carry = true },
    { "Blockers / Waiting", standup = true },
    "Meetings",
    "Reference",
    "TIL",
    { "Links", links = true },
  },

  --- Shorthands rewritten into norg links, each a Lua pattern plus either a `%s` URL
  --- template or a function, both fed the pattern's captures (or the whole match, when
  --- it has none). Empty here deliberately: which orgs and trackers to expand is an
  --- employer's business, so it belongs in the settings file, not a public repo.
  links = {},
}

local function resolve(buf) return buf and buf ~= 0 and buf or vim.api.nvim_get_current_buf() end

--- `config.sections` with its shorthand spelled out, so callers never have to care
--- whether an entry was written as a bare name or a table of flags.
--- @return { name: string, standup: boolean, carry: boolean, links: boolean }[]
function M.sections()
  local sections = {}
  for _, spec in ipairs(M.config.sections) do
    local flags = type(spec) == "table" and spec or {}
    local name = type(spec) == "string" and spec or spec[1]
    if type(name) ~= "string" then
      vim.notify("Journal: section " .. #sections + 1 .. " has no name", vim.log.levels.ERROR)
    else
      sections[#sections + 1] = {
        name = name,
        standup = flags.standup == true,
        carry = flags.carry == true,
        links = flags.links == true,
      }
    end
  end
  return sections
end

--- The config tables the settings file may write to, under the key it uses for each.
local settings_targets = {
  journal = function() return M.config end,
  standup = function() return require("will.standup").config end,
  github = function() return require("will.github").config end,
}

--- Reads `<notes_dir>/journal/wim.lua`, which lives with the notes rather than in this
--- repo so that an employer's org and tracker names stay out of a public one. Keys are
--- overwritten one level deep rather than deep-merged, because `links` and `sections` are
--- lists that a deep merge would splice into the defaults instead of replacing. A key the
--- defaults do not already have is a typo, and says so.
---
--- The file is run as Lua, so it is worth treating like any other code in this config.
--- It returns a table of per-module settings, e.g.
--- ```lua
--- return {
---   journal = {
---     links = {
---       { pattern = "KEY%-%d+", url = "https://tracker.example.com/browse/%s" },
---     },
---     sections = { { "Log", standup = true }, "Reference" },
---   },
--- }
--- ```
--- @return boolean whether a settings file was found and applied
function M.load_settings()
  local path = vim.fs.joinpath(vim.fn.expand(M.config.notes_dir), "journal", "wim.lua")
  if vim.fn.filereadable(path) == 0 then return false end

  local function complain(message) vim.notify(message, vim.log.levels.ERROR, { title = path }) end

  local chunk, syntax_error = loadfile(path)
  if not chunk then
    complain(tostring(syntax_error))
    return false
  end

  local ok, settings = pcall(chunk)
  if not ok then
    complain(tostring(settings))
    return false
  end
  if type(settings) ~= "table" then
    complain("must return a table, got a " .. type(settings))
    return false
  end

  for name, values in pairs(settings) do
    local target = settings_targets[name]
    if not target then
      complain("no module called " .. name .. ", expected journal, standup or github")
    else
      local config = target()
      for key, value in pairs(values) do
        if config[key] == nil then
          complain(name .. " has no setting called " .. key)
        else
          config[key] = value
        end
      end
    end
  end

  return true
end

--- The entry's own date, read off its filename, so opening yesterday's journal is dated
--- yesterday rather than today. Noon keeps the date clear of DST rounding.
local function entry_time(path)
  local year, month, day = path:match "(%d%d%d%d)-(%d%d)-(%d%d)"
  if not year then return nil end
  return os.time { year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 12 }
end

--- The most recent entry dated before `time`, wherever it lives. Entries sit in week
--- folders, so the one before a Monday is not a sibling, and after time off it may be
--- weeks back -- hence a walk of the whole journal rather than a guess at the filename.
--- @return string|nil path
local function previous_entry(time)
  local root = vim.fs.joinpath(vim.fn.expand(M.config.notes_dir), "journal")
  if vim.fn.isdirectory(root) == 0 then return nil end

  local path, found
  for name, kind in vim.fs.dir(root, { depth = 5 }) do
    local at = kind == "file" and name:match "%.norg$" and entry_time(vim.fs.basename(name))
    if at and at < time and (not found or at > found) then
      path, found = vim.fs.joinpath(root, name), at
    end
  end
  return path
end

--- Task states that belong to the day they were reached, rather than following the
--- author around until they are dealt with.
local settled_states = { done = true, cancelled = true }

--- @return string|nil the bare state of a list item, e.g. "undone", or nil if untasked
local function item_state(node)
  local state = node:field "state"
  if not state[1] then return nil end
  for child in state[1]:iter_children() do
    local name = child:type():match "^todo_item_(.+)$"
    if name then return name end
  end
  return nil
end

local function is_item(kind) return kind:match "^unordered_list%d$" or kind:match "^ordered_list%d$" end

--- Whether a list item's task is finished with, one way or the other. Shared with the
--- standup, which leaves these out of the Slack message on the same grounds a new entry
--- does not carry them forward: a finished task belongs to the log of the day it was
--- finished, not to the list of what is still outstanding.
--- @param node TSNode a list item
--- @return boolean
function M.settled(node) return settled_states[item_state(node) or ""] == true end

--- The last row a node has text on. A node whose range ends at column zero has run on to
--- the line below, its closing newline being part of it, so taking the end row at face
--- value claims a line belonging to whatever comes next.
local function last_row(node)
  local _, _, to, to_col = node:range()
  return to_col == 0 and to - 1 or to
end

--- Rows covered by settled items, nested children included: a finished parent takes its
--- subtree with it, since marking it done settles the lot. An unfinished item is kept but
--- still searched, so a done child of a live parent does not tag along.
local function settled_rows(node, drop)
  for child in node:iter_children() do
    if is_item(child:type()) and M.settled(child) then
      for row = child:range(), last_row(child) do
        drop[row] = true
      end
    else
      settled_rows(child, drop)
    end
  end
end

--- Text of a node's named field, trimmed, or nil when it has no such field.
local function field_text(node, name, source)
  local child = node and node:field(name)[1]
  return child and vim.trim(vim.treesitter.get_node_text(child, source)) or nil
end

--- The syntax tree of a buffer, or of a whole file read into a string, or nil when norg
--- cannot be parsed -- which is the case in a buffer the parser has not attached to.
--- @return TSNode|nil
local function parse(source)
  local get = type(source) == "number" and vim.treesitter.get_parser or vim.treesitter.get_string_parser
  local ok, parser = pcall(get, source, "norg")
  if not ok or not parser then return nil end
  return parser:parse()[1]:root()
end

--- Every anchor definition in the document, as a map of lower-cased label to URL. An
--- `[a-repo#324]` written on its own is an anchor declaration carrying no URL, so this is
--- what gives one back: to the standup, so the Slack message keeps a real link, and to
--- `gx`, so the URL opens without first going to look for it.
--- @return table<string, string>
function M.anchors(source, root)
  root = root or parse(source)
  if not root then return {} end

  local urls = {}
  local function walk(node)
    if node:type() == "anchor_definition" then
      local label, url
      for child in node:iter_children() do
        -- the description carries its own brackets, which the label does not
        if child:type() == "link_description" then
          label = vim.treesitter.get_node_text(child, source):sub(2, -2)
        elseif child:type() == "link_location" then
          url = field_text(child, "text", source)
        end
      end
      if label and url then urls[label:lower()] = url end
    end
    for child in node:iter_children() do
      walk(child)
    end
  end

  walk(root)
  return urls
end

--- The first heading called `name`, at any level and regardless of case, in document
--- order -- matching how the standup picks its sections out. `source` is whatever
--- get_node_text takes, so this serves both a buffer and a file read into a string.
local function find_heading(node, source, name)
  for child in node:iter_children() do
    if child:type():match "^heading%d$" then
      local title = child:field "title"
      title = title[1] and vim.trim(vim.treesitter.get_node_text(title[1], source)):lower()
      if title == name:lower() then return child end
    end
    local nested = find_heading(child, source, name)
    if nested then return nested end
  end
  return nil
end

--- Unfinished content under `name` in the entry at `path`, as the lines it was written
--- as: carrying the source across keeps indentation, nesting and markup intact rather
--- than rendering it into something subtly different. Alongside them come the anchor
--- definitions those lines lean on: a `[widget#324]` carried without the definition
--- behind it, which sits in another section, would be a label with nowhere to go.
--- @return string[] lines
--- @return { label: string, url: string }[] definitions
local function carried(path, name)
  local lines = vim.fn.readfile(path)
  local text = table.concat(lines, "\n")

  local root = parse(text)
  local heading = root and find_heading(root, text, name)
  if not heading then return {}, {} end

  local drop, first, last = {}, nil, nil
  settled_rows(heading, drop)
  local anchors, definitions, seen = M.anchors(text, root), {}, {}
  local function collect(node)
    if node:type() == "anchor_declaration" then
      if drop[node:range()] then return end
      for child in node:iter_children() do
        local label = child:type() == "link_description" and field_text(child, "text", text)
        local url = label and anchors[label:lower()]
        if url and not seen[label:lower()] then
          seen[label:lower()] = true
          definitions[#definitions + 1] = { label = label, url = url }
        end
      end
      return
    end
    for child in node:iter_children() do
      collect(child)
    end
  end

  for child, field in heading:iter_children() do
    if field == "content" then
      local from = child:range()
      first = first or from
      last = math.max(last or from, last_row(child))
      collect(child)
    end
  end

  local out = {}
  for row = first or 0, last or -1 do
    if not drop[row] then out[#out + 1] = lines[row + 1] end
  end
  -- dropping the settled items can leave blank lines stranded at either end
  while out[1] == "" do
    table.remove(out, 1)
  end
  while out[#out] == "" do
    table.remove(out)
  end
  return out, definitions
end

--- The section anchor definitions are collected under, if one is flagged for it. With no
--- such section the whole URL goes inline instead, which is what this repo's defaults do
--- on their own.
--- @return string|nil
local function links_section()
  for _, section in ipairs(M.sections()) do
    if section.carry and section.links then
      vim.notify("Journal: " .. section.name .. " cannot both carry and hold links", vim.log.levels.ERROR)
    elseif section.links then
      return section.name
    end
  end
  return nil
end

--- Lays the date and the section headings into a journal entry that has nothing in it
--- yet. An entry with any content is left alone, so this only ever fires on a new one.
--- @return boolean whether anything was written
function M.scaffold(buf)
  buf = resolve(buf)

  local time = entry_time(vim.api.nvim_buf_get_name(buf))
  if not time then return false end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  if #lines > 1 or (lines[1] or "") ~= "" then return false end

  -- carried first and laid out after, since the links section the definitions go under
  -- may well come before the section that needed them
  local content, definitions, seen = {}, {}, {}
  local source -- resolved on demand, and false once looked for and not found
  for _, section in ipairs(M.sections()) do
    if section.carry then
      if source == nil then source = previous_entry(time) or false end
      if source then
        local lines, used = carried(source, section.name)
        content[section.name] = lines
        for _, definition in ipairs(used) do
          if not seen[definition.label:lower()] then
            seen[definition.label:lower()] = true
            definitions[#definitions + 1] = definition
          end
        end
      end
    end
  end

  local holder = #definitions > 0 and links_section() or nil
  local skeleton = { os.date(M.config.date_format, time), "" }
  for _, section in ipairs(M.sections()) do
    skeleton[#skeleton + 1] = "* " .. section.name
    vim.list_extend(skeleton, content[section.name] or {})
    if section.name == holder then
      for _, definition in ipairs(definitions) do
        skeleton[#skeleton + 1] = ("   [%s]{%s}"):format(definition.label, definition.url)
      end
    end
  end

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, skeleton)
  return true
end

local entries = { "today", "yesterday", "tomorrow" }

--- @param when string|nil one of `entries`, defaulting to "today"
function M.open(when)
  when = when or entries[1]
  if not vim.tbl_contains(entries, when) then
    vim.notify("Journal: expected " .. table.concat(entries, ", ") .. ", got " .. when, vim.log.levels.ERROR)
    return
  end

  vim.cmd("Neorg journal " .. when)
  -- deferred: neorg creates and opens the entry from inside that command, and scheduling
  -- keeps this correct even if it ever stops doing so synchronously. The ftplugin will
  -- normally have scaffolded it already, which is why the write is conditional on the
  -- buffer being dirty rather than on this call having been the one to fill it.
  vim.schedule(function()
    M.scaffold()
    if vim.bo.modified then pcall(vim.cmd.write) end
  end)
end

--- Byte ranges that must not be rewritten: links that already exist, verbatim spans, and
--- ranged tags, which covers both `@code` blocks and the `@document.meta` header.
local protected = {
  link = true,
  anchor_definition = true,
  anchor_declaration = true,
  verbatim = true,
  inline_math = true,
  inline_comment = true,
  ranged_verbatim_tag = true,
}

local function protected_ranges(buf)
  local ok, parser = pcall(vim.treesitter.get_parser, buf, "norg")
  if not ok or not parser then return {} end

  local ranges = {}
  local function walk(node)
    if protected[node:type()] then
      local start_row, start_col, end_row, end_col = node:range()
      for row = start_row, end_row do
        ranges[row] = ranges[row] or {}
        table.insert(ranges[row], {
          from = row == start_row and start_col or 0,
          to = row == end_row and end_col or math.huge,
        })
      end
      return
    end
    for child in node:iter_children() do
      walk(child)
    end
  end

  walk(parser:parse()[1]:root())
  return ranges
end

local function overlaps(ranges, from, to)
  for _, range in ipairs(ranges or {}) do
    if from < range.to and to > range.from then return true end
  end
  return false
end

--- Shorthand references in one line, as byte offsets plus the URL they point at.
local function references(line)
  local found = {}

  for _, rule in ipairs(M.config.links) do
    local init = 1
    while true do
      local match = { line:find(rule.pattern, init) }
      local from, to = match[1], match[2]
      if not from then break end
      init = to + 1

      local captures = vim.list_slice(match, 3)
      if #captures == 0 then captures = { line:sub(from, to) } end

      -- a word character either side means a longer token got clipped, not a reference:
      -- rejects `XKEY-1` for a `KEY-%d+` rule, and the `com/repo#3` buried inside a bare
      -- github URL
      local clipped = line:sub(from - 1, from - 1):match "[%w%-/#]" or line:sub(to + 1, to + 1):match "[%w%-]"
      if not clipped and not overlaps(found, from - 1, to) then
        local url = rule.url
        url = type(url) == "function" and url(unpack(captures)) or url:format(unpack(captures))
        found[#found + 1] = { from = from - 1, to = to, text = line:sub(from, to), url = url }
      end
    end
  end

  return found
end

--- The row to write anchor definitions on, which is the end of the section's existing
--- content so new definitions land under any already there. A nil row means the section
--- is not in this buffer at all, e.g. an entry written before it was configured.
--- @return integer|nil
local function definitions_row(buf, name)
  local root = parse(buf)
  local heading = root and find_heading(root, buf, name)
  return heading and last_row(heading) + 1 or nil
end

--- Rewrites every configured shorthand into a norg link, skipping anything already inside
--- a link, a code block or verbatim text. With a section flagged to hold them, the URL is
--- parked there as an anchor definition and only `[the label]` is left on the line.
--- @return boolean whether anything was rewritten
function M.linkify(buf)
  buf = resolve(buf)
  local ranges = protected_ranges(buf)
  local window = vim.api.nvim_get_current_win()
  local cursor = vim.api.nvim_win_get_buf(window) == buf and vim.api.nvim_win_get_cursor(window) or nil
  local changed = false

  local section = links_section()
  local defined = section and M.anchors(buf) or {}
  local wanted, order = {}, {}

  for index, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local row = index - 1
    local edits = {}
    for _, reference in ipairs(references(line)) do
      if not overlaps(ranges[row], reference.from, reference.to) then edits[#edits + 1] = reference end
    end
    table.sort(edits, function(a, b) return a.from > b.from end)

    local text, shift = line, 0
    for _, edit in ipairs(edits) do
      local link = "{" .. edit.url .. "}[" .. edit.text .. "]"
      if section then
        link = "[" .. edit.text .. "]"
        -- a label differing only in case is the same reference, so it needs no second
        -- definition: the lookup is lower-cased, while the label is written as it was typed
        local key = edit.text:lower()
        if not defined[key] and not wanted[key] then
          wanted[key] = true
          order[#order + 1] = { label = edit.text, url = edit.url }
        end
      end
      text = text:sub(1, edit.from) .. link .. text:sub(edit.to + 1)
      -- keep the cursor on the same character: everything rewritten ahead of it grew
      if cursor and row == cursor[1] - 1 and edit.to <= cursor[2] then shift = shift + #link - (edit.to - edit.from) end
    end

    if text ~= line then
      vim.api.nvim_buf_set_lines(buf, row, row + 1, false, { text })
      changed = true
      if shift ~= 0 then vim.api.nvim_win_set_cursor(window, { cursor[1], math.min(cursor[2] + shift, #text) }) end
    end
  end

  if #order > 0 then
    local row = definitions_row(buf, section)
    local lines = {}

    -- an entry written before the section was configured has not got one, so it needs
    -- adding before anything can go under it
    if not row then
      row = vim.api.nvim_buf_line_count(buf)
      lines[#lines + 1] = "* " .. section
    end
    for _, anchor in ipairs(order) do
      lines[#lines + 1] = ("   [%s]{%s}"):format(anchor.label, anchor.url)
    end

    vim.api.nvim_buf_set_lines(buf, row, row, false, lines)
    changed = true

    -- definitions landing above the cursor push the line it is sitting on further down.
    -- The live position, not the one read at the start: the loop above may have nudged
    -- the column already.
    if cursor and row <= cursor[1] - 1 then
      local now = vim.api.nvim_win_get_cursor(window)
      vim.api.nvim_win_set_cursor(window, { now[1] + #lines, now[2] })
    end
  end

  return changed
end

local link_kinds = { link = true, anchor_definition = true, anchor_declaration = true }

--- The innermost link, anchor definition or anchor declaration the cursor is inside, or
--- nil when it is not in one at all.
local function link_at_cursor(buf)
  local ok, node = pcall(vim.treesitter.get_node, { bufnr = buf, lang = "norg" })
  if not ok then return nil end
  while node and not link_kinds[node:type()] do
    node = node:parent()
  end
  return node
end

--- The URL a link node leads to, and its label. Nil for a URL when the link points at a
--- heading or another file instead: those are a jump rather than something to open.
--- @param anchors table<string, string>|nil from `M.anchors`, looked up when not given
--- @return string|nil url
--- @return string|nil label
local function link_url(node, buf, anchors)
  local location, label
  for child in node:iter_children() do
    if child:type() == "link_location" then
      location = child
    elseif child:type() == "link_description" then
      label = field_text(child, "text", buf)
    end
  end

  -- a declaration is only a label; the URL is wherever that label was defined
  if not location then return label and (anchors or M.anchors(buf))[label:lower()] or nil, label end
  local kind = location:field "type"
  if not kind[1] or kind[1]:type() ~= "link_target_url" then return nil, label end
  return field_text(location, "text", buf), label
end

--- The URL the link under the cursor leads to, following a declaration through to the
--- definition that holds its URL. Nil when the cursor is not on a link, or when the link
--- points at a heading or another file instead, which neorg's own hop makes a better job of.
--- @return string|nil
function M.target(buf)
  buf = resolve(buf)
  local node = link_at_cursor(buf)
  if not node then return nil end
  return (link_url(node, buf))
end

--- Every link in the buffer that leads to a URL, with the row it sits on. Declarations
--- come back with the URL of their definition, so `[owl#3]` counts as a reference to the
--- pull request wherever it is written.
--- @return { row: integer, url: string, label: string|nil }[]
function M.links(buf)
  buf = resolve(buf)
  local root = parse(buf)
  if not root then return {} end

  local anchors, found = M.anchors(buf, root), {}
  local function walk(node)
    if link_kinds[node:type()] then
      local url, label = link_url(node, buf, anchors)
      if url then found[#found + 1] = { row = (node:range()), url = url, label = label } end
      return
    end
    for child in node:iter_children() do
      walk(child)
    end
  end

  walk(root)
  return found
end

--- Buffer-local wiring for norg files: linkify on leaving insert mode, and the keymap
--- that copies a standup message out of the buffer.
function M.attach(buf)
  buf = resolve(buf)

  -- Scaffolding hangs off the buffer rather than off `:Journal`, because an entry can be
  -- reached without going near that command -- `:Neorg journal today` in a session that
  -- has been open since yesterday, or just editing the file. Left unwritten on purpose:
  -- only an explicit `:Journal` should put a new file on disk.
  M.scaffold(buf)

  local tick = vim.api.nvim_buf_get_changedtick(buf)

  vim.api.nvim_create_autocmd("InsertLeave", {
    buffer = buf,
    desc = "Linkify issue and ticket references",
    callback = function()
      -- nothing typed since the last pass, so there is nothing new to rewrite
      if vim.api.nvim_buf_get_changedtick(buf) == tick then return end
      -- a reference just linkified is one there is no status drawn for yet
      if M.linkify(buf) then require("will.github").refresh(buf) end
      tick = vim.api.nvim_buf_get_changedtick(buf)
    end,
  })

  require("will.github").attach(buf, function() return M.links(buf) end)

  local keymap = require("will.utils").keymap
  keymap("n", "<localleader>s", function() require("will.standup").copy(buf) end, "Copy standup to clipboard", {
    buffer = buf,
  })

  -- Both keys are about reaching a link's target, and neither manages it here unaided.
  -- `gx` only ever looks at the word under the cursor, so on `[a-repo#324]` it hands the
  -- label to the browser; and nothing teaches it otherwise, because norg's highlight
  -- queries carry no `url` metadata for it to read (:h gx). `gd` is go-to-definition from
  -- whichever LSP has attached, and neorg's own server does not implement that method, so
  -- it answers that it is unsupported. Resolving the URL from the tree fixes the first and
  -- gives the second something to do, and following a declaration through to its
  -- definition means one keypress where before it took a hop to the definition and another
  -- from there.
  -- not unique: overriding the stock `gx`, which is a global mapping, is the point
  keymap("n", "gx", function()
    -- no norg link under the cursor, so fall back to what gx does anyway: a bare URL
    -- typed into an entry is not a link node, and should still open
    vim.ui.open(M.target(buf) or vim.fn.expand "<cfile>")
  end, "Open link under cursor", { buffer = buf, unique = false })

  local function follow()
    local url = M.target(buf)
    -- a link to a heading or another file has no URL to open, and is a jump neorg already
    -- knows how to make
    if url then return vim.ui.open(url) end
    vim.api.nvim_feedkeys(vim.keycode "<Plug>(neorg.esupports.hop.hop-link)", "m", false)
  end

  -- `gd` is claimed by will.lsp's go-to-definition as well, from LspAttach, so it has to
  -- be taken back whenever a client turns up. Nothing is lost by holding on to it: neorg's
  -- language server does not implement that method, so there `gd` only ever reported it as
  -- unsupported. Scheduled rather than run inline because which of the two LspAttach
  -- handlers goes first depends on whether will.lsp loaded before this ftplugin, which in
  -- turn depends on whether the entry was opened from an argument or from inside a running
  -- session; waiting until they have both been and gone sidesteps the question.
  local function map_follow() keymap("n", "gd", follow, "Follow link under cursor", { buffer = buf, unique = false }) end

  map_follow()
  vim.api.nvim_create_autocmd("LspAttach", {
    buffer = buf,
    desc = "Keep gd following norg links",
    callback = function() vim.schedule(map_follow) end,
  })
end

local configured = false

function M.setup()
  -- the keymaps below are `unique`, so a second call would raise rather than no-op the
  -- way requiring a module twice does
  if configured then return end
  configured = true

  M.load_settings()

  local keymap = require("will.utils").keymap

  vim.api.nvim_create_user_command("Journal", function(args) M.open(args.args ~= "" and args.args or nil) end, {
    nargs = "?",
    complete = function() return entries end,
    desc = "Open a journal entry with its date filled in",
  })
  vim.api.nvim_create_user_command("JournalLinkify", function() M.linkify() end, {
    desc = "Rewrite issue and ticket references as norg links",
  })
  vim.api.nvim_create_user_command(
    "JournalPRStatus",
    function() require("will.github").refresh(vim.api.nvim_get_current_buf(), { force = true }) end,
    { desc = "Refetch the review status of referenced pull requests" }
  )

  keymap("n", "<leader>nj", function() M.open "today" end, "Journal today")
  keymap("n", "<leader>ny", function() M.open "yesterday" end, "Journal yesterday")
  keymap("n", "<leader>nt", function() M.open "tomorrow" end, "Journal tomorrow")
  keymap("n", "<leader>nn", "<cmd>Neorg workspace notes<cr>", "Notes workspace")
end

return M
