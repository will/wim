--- Review status of referenced GitHub pull requests, drawn as virtual text at the end of
--- the lines that mention them. One `gh api graphql` call covers every reference in a
--- buffer, and the result is cached, so moving around the notes does not hit the network
--- for each line or each visit.
local M = {}

M.config = {
  --- Off means no `gh` calls and no annotations; `gh` missing from PATH means the same.
  enabled = true,
  --- Seconds a fetched status counts as fresh. Merged and closed ones never go stale.
  ttl = 300,
}

local ns = vim.api.nvim_create_namespace "will_github"

--- `owner/repo#number`, lower-cased, keyed by URL rather than by label because the label
--- is shorthand (`owl#3`) that only the settings file knows how to expand.
--- @return { key: string, owner: string, repo: string, number: integer }|nil
function M.parse(url)
  local owner, repo, kind, number = (url or ""):match "^https?://github%.com/([%w%-]+)/([%w%-%._]+)/(%a+)/(%d+)"
  if not owner or (kind ~= "pull" and kind ~= "issues") then return nil end
  return { key = (owner .. "/" .. repo .. "#" .. number):lower(), owner = owner, repo = repo, number = tonumber(number) }
end

local fragment = [[
fragment item on IssueOrPullRequest {
  __typename
  ... on Issue { state }
  ... on PullRequest {
    state isDraft reviewDecision
    author { login }
    reviewRequests(first: 20) {
      nodes { requestedReviewer { ... on User { login } ... on Team { slug } ... on Bot { login } ... on Mannequin { login } } }
    }
    latestOpinionatedReviews(first: 20) { nodes { state } }
    reviewThreads(first: 100) { nodes { isResolved } }
    commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
  }
}]]

--- One query for any number of references, aliased per repository and number so the
--- answer can be matched back up. Owner and repo are safe to splice in: `parse` only lets
--- through the characters GitHub allows in them.
--- @return string query
--- @return table<string, string> aliases, `r1.n12` to key
function M.query(refs)
  local repos, order, aliases = {}, {}, {}
  for _, ref in ipairs(refs) do
    local name = ref.owner .. "/" .. ref.repo
    if not repos[name] then
      repos[name] = { ref = ref, alias = "r" .. #order + 1, numbers = {} }
      order[#order + 1] = name
    end
    repos[name].numbers[ref.number] = ref.key
  end

  local lines = { "query {", "  viewer { login }" }
  for _, name in ipairs(order) do
    local repo = repos[name]
    lines[#lines + 1] = ('  %s: repository(owner: "%s", name: "%s") {'):format(
      repo.alias,
      repo.ref.owner,
      repo.ref.repo
    )
    local numbers = vim.tbl_keys(repo.numbers)
    table.sort(numbers)
    for _, number in ipairs(numbers) do
      lines[#lines + 1] = ("    n%d: issueOrPullRequest(number: %d) { ...item }"):format(number, number)
      aliases[repo.alias .. ".n" .. number] = repo.numbers[number]
    end
    lines[#lines + 1] = "  }"
  end
  lines[#lines + 1] = "}"
  lines[#lines + 1] = fragment
  return table.concat(lines, "\n"), aliases
end

--- Runs a query through `gh` and hands back the decoded response, or nil and a reason.
--- `gh` exits non-zero whenever the response carries errors, including when one repository
--- in an otherwise good batch is not found, so the exit code alone is not a verdict.
--- Replaceable, which is how the tests keep off the network.
--- @param callback fun(response: table|nil, err: string|nil)
local function run_gh(query, callback)
  vim.system({ "gh", "api", "graphql", "-f", "query=" .. query }, { text = true }, function(result)
    local ok, decoded = pcall(vim.json.decode, result.stdout or "", { luanil = { object = true, array = true } })
    vim.schedule(function()
      if ok and type(decoded) == "table" and decoded.data then return callback(decoded) end
      callback(nil, vim.trim(result.stderr or "") ~= "" and vim.trim(result.stderr) or "no data in gh's response")
    end)
  end)
end
M.run = run_gh

local function nodes(connection) return connection and connection.nodes or {} end

--- The decision GitHub would show, worked out from the reviews when the repo does not
--- require any: there `reviewDecision` is always null, however the reviews went.
local function decision(item)
  if item.reviewDecision then return item.reviewDecision end
  local approved = false
  for _, review in ipairs(nodes(item.latestOpinionatedReviews)) do
    if review.state == "CHANGES_REQUESTED" then return "CHANGES_REQUESTED" end
    approved = approved or review.state == "APPROVED"
  end
  return approved and "APPROVED" or nil
end

local function checks(item)
  local commit = nodes(item.commits)[1]
  local rollup = commit and commit.commit and commit.commit.statusCheckRollup
  return rollup and rollup.state or nil
end

--- What a reference needs, from the point of view of whoever is logged in to `gh`: on
--- their own PR that is anything blocking the merge, on somebody else's it is whether
--- their review has been asked for. Highlight groups are the diagnostic ones so they
--- follow the colourscheme: error and warn need you, info is waiting on others, ok is
--- good to go.
--- @return { text: string, hl: string }|nil
function M.status(item, viewer)
  if type(item) ~= "table" then return nil end
  if item.__typename == "Issue" then
    return { text = item.state == "OPEN" and "open issue" or "closed issue", hl = "Comment" }
  end
  if item.__typename ~= "PullRequest" then return nil end

  if item.state == "MERGED" then return { text = "merged", hl = "Comment" } end
  if item.state == "CLOSED" then return { text = "closed", hl = "Comment" } end
  if item.isDraft then return { text = "draft", hl = "DiagnosticHint" } end

  local requested, asked = {}, false
  for _, node in ipairs(nodes(item.reviewRequests)) do
    local reviewer = node.requestedReviewer or {}
    local name = reviewer.login or reviewer.slug
    if name then requested[#requested + 1] = name end
    asked = asked or (viewer ~= nil and reviewer.login == viewer)
  end

  local verdict = decision(item)
  local mine = viewer ~= nil and item.author ~= nil and item.author.login == viewer

  if not mine then
    if asked then return { text = "your review requested", hl = "DiagnosticWarn" } end
    if verdict == "APPROVED" then return { text = "approved", hl = "DiagnosticOk" } end
    if verdict == "CHANGES_REQUESTED" then return { text = "changes requested", hl = "DiagnosticInfo" } end
    return { text = "awaiting review", hl = "DiagnosticInfo" }
  end

  local ci = checks(item)
  if verdict == "CHANGES_REQUESTED" then return { text = "changes requested", hl = "DiagnosticError" } end
  if ci == "FAILURE" or ci == "ERROR" then return { text = "checks failing", hl = "DiagnosticError" } end

  local unresolved = 0
  for _, thread in ipairs(nodes(item.reviewThreads)) do
    if not thread.isResolved then unresolved = unresolved + 1 end
  end
  if unresolved > 0 then
    return { text = unresolved .. " unresolved thread" .. (unresolved == 1 and "" or "s"), hl = "DiagnosticWarn" }
  end

  if verdict == "APPROVED" then
    if ci == "PENDING" or ci == "EXPECTED" then return { text = "approved, checks running", hl = "DiagnosticOk" } end
    return { text = "approved, ready to merge", hl = "DiagnosticOk" }
  end
  if #requested == 0 then return { text = "no reviewers requested", hl = "DiagnosticWarn" } end
  return { text = "waiting on " .. table.concat(requested, ", "), hl = "DiagnosticInfo" }
end

--- key -> { status = table|false, at = seconds, final = boolean }. `false` is a reference
--- that resolved to nothing, e.g. a repository `gh` cannot see, so it is not asked about
--- again until it goes stale like anything else.
local cache = {}
local inflight = {}
local warned = false

--- Forgets everything fetched, for the tests.
function M.reset()
  cache, inflight, warned = {}, {}, false
end

local function fresh(key)
  local entry = cache[key]
  return entry ~= nil and (entry.final or os.time() - entry.at < M.config.ttl)
end

--- Per-buffer function returning the references to annotate, as `{ row, url, label }`.
local sources = {}

--- Draws whatever the cache knows about onto the buffer, one chunk per line: just the
--- status when the line mentions one PR, and each label with its status when it mentions
--- several, since a bare list of statuses would not say which was which.
local function render(buf)
  if not vim.api.nvim_buf_is_valid(buf) or not sources[buf] then return end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

  local rows, order = {}, {}
  for _, ref in ipairs(sources[buf]()) do
    local parsed = M.parse(ref.url)
    local entry = parsed and cache[parsed.key]
    if entry and entry.status then
      local line = rows[ref.row]
      if not line then
        line = { seen = {} }
        rows[ref.row] = line
        order[#order + 1] = ref.row
      end
      if not line.seen[parsed.key] then
        line.seen[parsed.key] = true
        line[#line + 1] = { label = ref.label or parsed.key, status = entry.status }
      end
    end
  end

  for _, row in ipairs(order) do
    local line, chunks = rows[row], {}
    for _, item in ipairs(line) do
      chunks[#chunks + 1] = { "  " }
      if #line > 1 then chunks[#chunks + 1] = { item.label .. " ", "Comment" } end
      chunks[#chunks + 1] = { "● " .. item.status.text, item.status.hl }
    end
    vim.api.nvim_buf_set_extmark(buf, ns, row, 0, { virt_text = chunks, virt_text_pos = "eol", hl_mode = "combine" })
  end
end

local function store(response, aliases)
  local viewer = response.data.viewer and response.data.viewer.login
  for alias, key in pairs(aliases) do
    local repo_alias, number_alias = alias:match "^(.-)%.(.+)$"
    local repo = response.data[repo_alias]
    local item = type(repo) == "table" and repo[number_alias] or nil
    local status = M.status(item, viewer)
    local final = type(item) == "table" and item.state ~= nil and item.state ~= "OPEN"
    cache[key] = { status = status or false, at = os.time(), final = final }
  end
end

--- Redraws from the cache, and fetches whatever in the buffer is missing or stale. The
--- redraw comes first so a revisit shows the last known status straight away rather than
--- blank lines until `gh` answers.
--- @param opts { force: boolean }|nil force refetches even what is still fresh
function M.refresh(buf, opts)
  if not M.config.enabled or not sources[buf] then return end
  render(buf)
  if vim.fn.executable "gh" == 0 and M.run == run_gh then return end

  local wanted, refs = {}, {}
  for _, ref in ipairs(sources[buf]()) do
    local parsed = M.parse(ref.url)
    if parsed and not wanted[parsed.key] and not inflight[parsed.key] then
      if (opts and opts.force) or not fresh(parsed.key) then
        wanted[parsed.key] = true
        refs[#refs + 1] = parsed
      end
    end
  end
  if #refs == 0 then return end

  local query, aliases = M.query(refs)
  for key in pairs(wanted) do
    inflight[key] = true
  end
  M.run(query, function(response, err)
    for key in pairs(wanted) do
      inflight[key] = nil
    end
    if not response then
      if not warned then
        warned = true
        vim.notify("PR status unavailable: " .. tostring(err), vim.log.levels.WARN)
      end
      return
    end
    store(response, aliases)
    for other in pairs(sources) do
      render(other)
    end
  end)
end

--- Starts annotating a buffer. `collect` is called on every redraw rather than once, so
--- references added since, and lines that have moved, are picked up.
--- @param collect fun(): { row: integer, url: string, label: string|nil }[]
function M.attach(buf, collect)
  sources[buf] = collect
  local group = vim.api.nvim_create_augroup("will_github_" .. buf, { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost" }, {
    group = group,
    buffer = buf,
    desc = "Refresh PR review status",
    callback = function() M.refresh(buf) end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      sources[buf] = nil
      vim.api.nvim_del_augroup_by_id(group)
    end,
  })
  -- scheduled: the ftplugin attaches from FileType, before the norg parser has the buffer
  vim.schedule(function() M.refresh(buf) end)
end

M.namespace = ns

return M
