-- Jump between a ruby file and its spec: app/models/user.rb <-> spec/models/user_spec.rb
local M = {}

local pairings = {
  { "/app/(.*)%.rb$", "/spec/%1_spec.rb" },
  { "/spec/(.*)_spec%.rb$", "/app/%1.rb" },
}

---@param path string
---@return string?
function M.find(path)
  for _, pairing in ipairs(pairings) do
    local other, matched = path:gsub(pairing[1], pairing[2])
    if matched > 0 then return other end
  end
end

--- Open the other file, or start it if it does not exist yet
---@param command "edit"|"split"|"vsplit"
function M.open(command)
  local other = M.find(vim.api.nvim_buf_get_name(0))
  if not other then return vim.notify("No other file for this one", vim.log.levels.WARN) end
  vim.cmd[command](vim.fn.fnameescape(other))
end

function M.setup()
  for name, command in pairs { Other = "edit", OtherSplit = "split", OtherVSplit = "vsplit" } do
    vim.api.nvim_create_user_command(name, function() M.open(command) end, { desc = "Other file" })
  end
end

return M
